import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'package:kinnee/repository/models/models.dart';

import 'repository.dart';

/// Экспонирование: маскированные копии моделей пользователя в общие домены
/// (docs/ai/01-architecture.md, «Экспонирование»).
///
/// Инвариант: одна модель - один кластер - одна политика доступа. Оригиналы
/// (User-модель, статусы, личные задачи и события) лежат только в приватном
/// кластере владельца - это его истина. То, что владелец готов показать
/// домену, лежит ОТДЕЛЬНЫМИ моделями в кластере домена и приходит
/// соучастникам обычным синком:
///   - профиль участника [MemberProfile] (имя) - в каждый общий домен;
///   - маскированная копия статуса ([ContextStateNode.maskedCopy]) - в каждый
///     домен из `sharedDomainIds`;
///   - маскированная копия «Занят» личной задачи/события со временем - в
///     каждый общий домен: период, буферы и категория, без названия,
///     описания и гео.
/// Синхронизация односторонняя: изменение оригинала подтягивает копии, отзыв
/// расшаривания и удаление оригинала удаляют копию; обратной связи нет.
/// Копии пишутся только для СВОИХ оригиналов - чужие копии приходят синком и
/// здесь не трогаются.
///
/// Копии - производные данные: их не мигрируют, а пересобирают. Запускается
/// из Repository после сохранения оригинала ([Repository.exposition]) и
/// сверкой [reconcile] - при старте приложения и на входе в таймлайн. Сверка
/// идемпотентна и восстанавливает отсутствующие копии (например, не доехавшие
/// из-за отклонённого батча синка).
class Exposition {
  Exposition(this._repo);

  final Repository _repo;
  static const Uuid _uuid = Uuid();

  /// Горизонт «Занят»: личное дело экспонируется, пока его период попадает
  /// в окно от месяца назад до года вперёд - старые копии не копятся у
  /// участников и не рассказывают о занятости годовичной давности.
  static const Duration pastHorizon = Duration(days: 30);
  static const Duration futureHorizon = Duration(days: 365);

  /// Попадает ли период в горизонт «Занят». Без времени - нет.
  static bool inBusyHorizon(TimeRange? range, {DateTime? now}) {
    if (range == null) return false;
    final at = now ?? DateTime.now();
    return !range.end.isBefore(at.subtract(pastHorizon)) &&
        !range.start.isAfter(at.add(futureHorizon));
  }

  /// Детерминированный id копии: один оригинал в одном домене - всегда одна
  /// и та же модель, поэтому повторное экспонирование обновляет, а не
  /// плодит копии.
  static String copyId(String sourceId, String domainId) => _uuid.v5(
        Uuid.NAMESPACE_URL,
        'kinnee/exposition/$sourceId@$domainId',
      );

  static String profileId(String userId, String domainId) =>
      copyId('user:$userId', domainId);

  static String stateCopyId(String stateId, String domainId) =>
      copyId('state:$stateId', domainId);

  static String busyCopyId(String modelId, String domainId) =>
      copyId('busy:$modelId', domainId);

  /// Карточка участника домена для читателей, работающих с `User`: своя
  /// User-модель целиком; чужая - из профиля-копии (id + имя), null, если
  /// профиль ещё не приехал. Настоящую чужую User-модель не читает никто.
  static User? profileCard(Repository repo, String domainId, String userId,
      [int? subscriberId]) {
    if (userId == repo.myId) return repo.getModel<User>(userId);
    return repo
        .getModel<MemberProfile>(profileId(userId, domainId), subscriberId)
        ?.toUserCard();
  }

  /// Обработать сохранённые оригиналы: создать, обновить или удалить копии.
  /// Ошибка на одном оригинале не обрывает экспонирование остальных; после
  /// ошибки отпечаток сбрасывается, чтобы следующая сверка прошла по всем
  /// делам, а не пропустила починку.
  Future<void> onModelsSaved(Iterable<Model> models) async {
    final myId = _repo.myId;
    if (myId == null) return;
    for (final model in models) {
      try {
        if (model is User && model.id == myId) {
          await exposeProfile(model);
        } else if (model is ContextStateNode &&
            model.ownerId == myId &&
            !model.isExpositionCopy) {
          await exposeState(model);
        } else if (model is Schedulable && !model.isExpositionCopy) {
          await exposeSchedulable(model);
        }
      } catch (e) {
        _lastFingerprint = null;
        alphaLog('exposition.failed', id: model.id, status: model.type, error: e);
      }
    }
  }

  /// Оригинал удалён - убрать его копии из всех моих общих доменов.
  /// Копию «Занят» ищем по детерминированному id, а не по связям оригинала:
  /// к этому моменту их уже мог разорвать список задач (`removeTask`).
  Future<void> onModelDeleted(Model model) async {
    final myId = _repo.myId;
    if (myId == null) return;
    if (model is ContextStateNode &&
        !model.isExpositionCopy &&
        model.ownerId == myId) {
      for (final domainId in _sharedDomainIds()) {
        final copy =
            _localModel<ContextStateNode>(stateCopyId(model.id, domainId));
        if (copy != null) await _removeCopy(copy, domainId);
      }
      return;
    }
    if (model is Schedulable && !model.isExpositionCopy) {
      for (final domainId in _sharedDomainIds()) {
        final copy = _localModel(busyCopyId(model.id, domainId));
        if (copy != null) await _removeCopy(copy, domainId);
      }
    }
  }

  /// Профиль участника в каждый общий домен, где я состою.
  Future<void> exposeProfile(User me) async {
    for (final domainId in _sharedDomainIds()) {
      final domain = _domain(domainId);
      if (domain == null) continue;
      final id = profileId(me.id, domainId);
      final existing = _localModel<MemberProfile>(id);
      if (existing != null &&
          existing.name == me.name &&
          existing.firstName == me.firstName &&
          existing.lastName == me.lastName) {
        // Копия есть, а ссылки из домена на неё нет - восстановить.
        await _relink(domainId, id, existing.type);
        continue;
      }
      final profile = existing == null
          ? MemberProfile(
              id: id,
              userId: me.id,
              name: me.name,
              firstName: me.firstName,
              lastName: me.lastName,
            )
          : existing.copyWith(
              name: me.name,
              firstName: me.firstName,
              lastName: me.lastName,
            );
      profile.parents
        ..clear()
        ..[domainId] = 'Domain';
      await _repo.saveModels([profile, _withChild(domain, id, profile.type)]);
    }
  }

  /// Маскированная копия статуса - в каждый домен из `sharedDomainIds`;
  /// из доменов, где расшаривание отозвано, копия удаляется.
  Future<void> exposeState(ContextStateNode state) async {
    for (final domainId in _sharedDomainIds()) {
      final domain = _domain(domainId);
      if (domain == null) continue;
      final copyId = stateCopyId(state.id, domainId);
      final existing = _localModel<ContextStateNode>(copyId);
      if (!state.sharedDomainIds.contains(domainId)) {
        if (existing != null) {
          await _removeCopy(existing, domainId);
        } else if (domain.children.containsKey(copyId)) {
          await _repo.saveModel(_withoutChild(domain, copyId));
        }
        continue;
      }
      final copy = state.maskedCopy(copyId: copyId, domainId: domainId);
      if (existing == null) {
        await _repo.saveModels([copy, _withChild(domain, copyId, copy.type)]);
        continue;
      }
      if (jsonEncode(existing.toJson()) != jsonEncode(copy.toJson())) {
        await _repo.saveModel(copy);
      }
      await _relink(domainId, copyId, existing.type);
    }
  }

  /// Маскированная копия «Занят» личной задачи/события - в КАЖДЫЙ мой общий
  /// домен (соучастники видят, что я занят, без деталей). Задачи и события,
  /// лежащие в общем домене, целиком видны его участникам - копий не нужно;
  /// без времени («Занят» не бывает) и за горизонтом копий тоже нет. Если
  /// оригинал перестал подходить, прежние копии убираются.
  Future<void> exposeSchedulable(Schedulable schedulable) async {
    final original = schedulable as Model;
    final myId = _repo.myId;
    if (myId == null) return;
    final personal = _isPersonalForSure(original);
    final inHorizon = inBusyHorizon(schedulable.timeRange);
    // Показываем только точно личное в горизонте; точно НЕ показываем
    // чужое, дело общего домена и вышедшее за горизонт. null - предки ещё
    // не приехали: существующую копию не трогаем и новую не создаём.
    final exposed = personal == true && inHorizon;
    final retract = personal == false || (personal == true && !inHorizon);
    for (final domainId in _sharedDomainIds()) {
      final domain = _domain(domainId);
      if (domain == null) continue;
      final copyId = busyCopyId(original.id, domainId);
      final existing = _localModel(copyId);
      if (!exposed) {
        if (retract) {
          if (existing != null) {
            await _removeCopy(existing, domainId);
          } else if (domain.children.containsKey(copyId)) {
            await _repo.saveModel(_withoutChild(domain, copyId));
          }
        }
        continue;
      }
      final copy = maskedBusyCopy(original,
          copyId: copyId, domainId: domainId, ownerId: myId);
      if (existing == null) {
        await _repo.saveModels([copy, _withChild(domain, copyId, copy.type)]);
        continue;
      }
      if (jsonEncode(existing.toJson()) != jsonEncode(copy.toJson())) {
        await _repo.saveModel(copy);
      }
      await _relink(domainId, copyId, existing.type);
    }
  }

  /// Маска «Занят»: период, подготовка (только длительность - маршрут это
  /// гео и подпись к нему), восстановление и категория приватности.
  /// Название, описание, исполнитель, сроки, факт завершения, гео-точка и
  /// политика оповещений не показываются. Участник копии - владелец:
  /// карточка встаёт на его нить в групповом виде.

  static Model maskedBusyCopy(Model original,
      {required String copyId, required String domainId, required String ownerId}) {
    final json = Map<String, dynamic>.from(original.toJson());
    for (final field in ['title', 'description', 'executorId']) {
      if (json.containsKey(field)) json[field] = '';
    }
    for (final field in [
      'dueAt',
      'completedAt',
      'createdAt',
      'notificationPolicy',
      'geo', // ключ geoToJson(): GeoPoint задачи
    ]) {
      if (json.containsKey(field)) json[field] = null;
    }
    if (json['prepBuffer'] is Map) {
      json['prepBuffer'] = Map<String, dynamic>.from(json['prepBuffer'] as Map)
        ..['startGeo'] = null
        ..['endGeo'] = null
        ..['routeLabel'] = '';
    }
    json['participantIds'] = <String>[ownerId];
    if (json.containsKey('originatorId')) json['originatorId'] = ownerId;
    json['id'] = copyId;
    json['children'] = <String, String>{};
    json['parents'] = <String, String>{domainId: 'Domain'};
    json['sourceId'] = original.id;
    // Факт завершения - тоже личное: переворот isCompleted раскрывал бы
    // соучастникам момент досрочного завершения дела. Копия стабильна -
    // «Занят» виден до конца периода.
    if (json.containsKey('isCompleted')) json['isCompleted'] = false;
    // Срок действия копии ставит автор: конец дела плюс месяц - ровно тогда
    // дело выходит за горизонт «Занят». Просроченную копию автор убирает
    // сам, если не убрал - сборщик администратора домена; читатели её уже
    // не показывают.
    final end = (original as Schedulable).timeRange?.end;
    json['copyExpiresAt'] = end?.add(pastHorizon).toIso8601String();
    return original is Task ? Task.fromJson(json) : TimelineEvent.fromJson(json);
  }

  /// Сверка оригиналов и копий: производные данные не мигрируют, их
  /// пересобирают. Запускается при старте ([Repository.reconcileExposition])
  /// и на входе в таймлайн; идемпотентна - пишет только то, чего ещё нет:
  ///   - профиль - в каждый общий домен;
  ///   - расшаренный статус: копия создаётся или обновляется;
  ///   - личные задачи и события в горизонте «Занят»: копия создаётся, если
  ///     её ещё нет;
  ///   - свои копии, чей оригинал больше не расшарен либо вышел за
  ///     горизонт, удаляются;
  ///   - в доменах, где я администратор, - сборщик мусора: просроченные
  ///     копии «Занят» участников, которые их сами не убрали.
  ///
  /// Отсутствие оригинала на устройстве - не удаление: копию убирают только
  /// явное удаление ([onModelDeleted]), отзыв или истёкший срок действия
  /// ([Schedulable.copyExpiresAt]). На новом устройстве домен может
  /// приехать раньше личных данных - сверка не должна стирать живые копии.
  Future<void> reconcile() async {
    try {
      final running = _reconciling;
      if (running != null) {
        // Запуск во время сверки не теряем: после текущей - один повтор.
        _rerunRequested = true;
        await running;
        return;
      }
      final future = _reconcile();
      _reconciling = future;
      try {
        await future;
      } finally {
        _reconciling = null;
      }
      if (_rerunRequested) {
        _rerunRequested = false;
        await reconcile();
      }
    } catch (e) {
      _lastFingerprint = null;
      alphaLog('exposition.reconcile.failed', error: e);
    }
  }

  Future<void>? _reconciling;
  bool _rerunRequested = false;
  String? _lastFingerprint;

  Future<void> _reconcile() async {
    final myId = _repo.myId;
    if (myId == null) return;
    final me = _repo.me;
    final domainIds = _sharedDomainIds().toSet();
    if (domainIds.isEmpty) return;
    // Сверка идёт по каждому входу в таймлайн и изменению с удалённого
    // хранилища; в устойчивом состоянии она ничего не пишет. Чтобы не
    // перебирать все личние дела каждый раз, запоминаем отпечаток графа.
    final fingerprint = _fingerprint(domainIds);
    if (fingerprint == _lastFingerprint) return;
    await exposeProfile(me);
    for (final state in _myStates(me)) {
      await exposeState(state);
    }
    for (final model in _myPersonalSchedulables(me)) {
      await exposeSchedulable(model as Schedulable);
    }
    await _collectGarbage(domainIds);
    _lastFingerprint = _fingerprint(domainIds);
  }

  /// Отпечаток того, что влияет на состав копий: число детей пользователя
  /// (появилось/пропало личное дело или статус), день (дела выходят за
  /// горизонт «Занят»), число детей общих доменов и счётчик записей
  /// хранилища. Счётчик обязателен: задача, приехавшая с удалённого ПОД уже
  /// посчитанным списком (на новом устройстве списки доходят раньше задач),
  /// не меняет ни детей пользователя, ни детей доменов - без счётчика
  /// сверка пропускала бы её до смены дня.
  String _fingerprint(Set<String> domainIds) {
    final me = _repo.me;
    return '${me.children.length}'
        // День - чтобы дела, выходящие за горизонт «Занят», убирались.
        '|${DateTime.now().day}'
        '|${_repo.localStorage.writes}'
        '|${domainIds.map((id) => '$id:${_domain(id)?.children.length}').join(',')}';
  }

  /// Мои статусы-оригиналы: лежат в `me.children`.
  Iterable<ContextStateNode> _myStates(User me) sync* {
    for (final id in me.children.keys) {
      final model = _localModel<ContextStateNode>(id);
      if (model != null && model.ownerId == me.id && !model.isExpositionCopy) {
        yield model;
      }
    }
  }

  /// Мои личные задачи и события: под моим пользователем (списки и их
  /// задачи, списки под задачами - подзадачи) и в моих личных доменах.
  /// Копии «Занят» не входят; горизонт проверяет [exposeSchedulable].
  Iterable<Model> _myPersonalSchedulables(User me) sync* {
    final seen = <String>{};
    for (final id in me.children.keys) {
      yield* _schedulablesUnder(id, 0, seen);
    }
    for (final id in me.domainsIds) {
      final domain = _domain(id);
      if (domain == null || !domain.isPersonal) continue;
      for (final childId in domain.children.keys) {
        yield* _schedulablesUnder(childId, 0, seen);
      }
    }
  }

  Iterable<Model> _schedulablesUnder(String id, int depth, Set<String> seen) sync* {
    if (depth > 8 || !seen.add(id)) return;
    final model = _localModel(id);
    if (model == null) return;
    if (model is Schedulable) {
      if (!model.isExpositionCopy) yield model;
      // Подзадачи: список под задачей.
      for (final entry in model.children.entries) {
        if (entry.value == 'TaskList') {
          yield* _schedulablesUnder(entry.key, depth + 1, seen);
        }
      }
      return;
    }
    if (model is TaskList) {
      for (final taskId in model.taskIds) {
        yield* _schedulablesUnder(taskId, depth + 1, seen);
      }
      for (final entry in model.children.entries) {
        if (entry.value == 'Task' || entry.value == 'TimelineEvent') {
          yield* _schedulablesUnder(entry.key, depth + 1, seen);
        }
      }
    }
  }

  /// Сборщик мусора в моих общих доменах:
  ///   - свои копии, чей оригинал точно больше не показывается (перестал
  ///     быть личным, вышел за горизонт «Занят», истёк срок), убирает автор;
  ///   - в домене, где я администратор (`originatorId`), - просроченные
  ///     копии «Занят» участников, которые их сами не убрали: срок действия
  ///     копии ставит автор, и удалять чужое можно только по нему.
  ///
  /// Оригинала нет на устройстве или его предки ещё не приехали - копию не
  /// трогаем (см. [reconcile]).
  Future<void> _collectGarbage(Set<String> domainIds) async {
    final myId = _repo.myId;
    if (myId == null) return;
    for (final domainId in domainIds) {
      final domain = _domain(domainId);
      if (domain == null) continue;
      for (final childId in domain.children.keys.toList()) {
        final copy = _localModel(childId);
        if (copy is ContextStateNode &&
            copy.isExpositionCopy &&
            copy.ownerId == myId) {
          final original = _localModel<ContextStateNode>(copy.sourceId);
          if (original != null &&
              !original.sharedDomainIds.contains(domainId)) {
            await _removeCopy(copy, domainId);
          }
        } else if (copy is Schedulable && copy.isExpositionCopy) {
          if (copy.participantIds.contains(myId)) {
            final original = _localModel(copy.sourceId);
            final personal =
                original == null ? null : _isPersonalForSure(original);
            final outOfHorizon = original is Schedulable &&
                personal == true &&
                !inBusyHorizon(original.timeRange);
            if (personal == false || outOfHorizon || copy.isExpiredCopy) {
              await _removeCopy(copy, domainId);
            }
          } else if (domain.originatorId == myId && copy.isExpiredCopy) {
            await _removeCopy(copy, domainId);
          }
        }
      }
    }
  }

  /// Новый экземпляр домена с ребёнком [childId]. Править экземпляр,
  /// полученный из хранилища, нельзя: он может уже стоять в очереди на
  /// отправку (хранилище отдаёт тот же объект), и синк, сработавший до
  /// того, как ребёнок попадёт в очередь, унесёт ссылку без модели -
  /// правила (`children/$chid`) отвергают такой батч, и синк зацикливается.
  Domain _withChild(Domain domain, String childId, String type) {
    final next = _withRegistry(domain).copyWith();
    next.children[childId] = type;
    return next;
  }

  /// Новый экземпляр домена без ребёнка [childId] (см. [_withChild]).
  Domain _withoutChild(Domain domain, String childId) {
    final next = _withRegistry(domain).copyWith();
    next.children.remove(childId);
    return next;
  }

  /// Домен с id реестра, если реестр уже известен. Правила требуют у
  /// контейнера непустой `registryId`; неизвестный id здесь не придумываем:
  /// пустой реестр Isar не хранит, синк бы его не увидел. Синк сам присвоит
  /// id реестру нового контейнера и перенесёт его на отправляемый экземпляр
  /// (Repository.syncWithRemoteStorage).
  Domain _withRegistry(Domain domain) {
    if (domain.registryId.isNotEmpty) return domain;
    final registryId =
        _repo.localStorage.getRegistry(parentId: domain.id, count: 1)?.id;
    return registryId == null || registryId.isEmpty
        ? domain
        : domain.copyWith(registryId: registryId);
  }

  /// Ссылка из домена на уже существующую копию, если её нет. Домен берём
  /// заново: пока сохранялась копия, его могли править.
  Future<void> _relink(String domainId, String copyId, String type) async {
    final domain = _domain(domainId);
    if (domain != null && !domain.children.containsKey(copyId)) {
      await _repo.saveModel(_withChild(domain, copyId, type));
    }
  }

  /// Убрать копию из домена. Домен берём заново: каждое чтение локального
  /// хранилища даёт новый экземпляр (Isar), и записав тот, что держали с
  /// начала сверки, мы бы затерли ссылки на копии, добавленные за её время.
  Future<void> _removeCopy(Model copy, String domainId) async {
    final domain = _domain(domainId);
    if (domain != null && domain.children.containsKey(copy.id)) {
      await _repo.saveModel(_withoutChild(domain, copy.id));
    }
    _repo.deleteModel(copy);
  }

  /// Общие домены, где я состою: личные домены не экспонируются (в них,
  /// кроме меня, никого нет), чужие без участия - тоже. Домены берем и из
  /// `domainsIds`, и из `children` (так их ссылал старый `Model.linkTo`).
  Iterable<String> _sharedDomainIds() sync* {
    final me = _repo.me;
    final ids = <String>{...me.domainsIds};
    for (final entry in me.children.entries) {
      if (entry.value == 'Domain') ids.add(entry.key);
    }
    for (final id in ids) {
      final domain = _domain(id);
      if (domain == null || domain.isPersonal) continue;
      if (!domain.participantsIds.contains(me.id)) continue;
      yield id;
    }
  }

  /// Личное ли это дело для «Занят»: true - под моим пользователем или в
  /// моём личном домене; false - точно нет (в общем домене или под чужим
  /// пользователем); null - цепочка предков ещё не приехала (новое
  /// устройство), суждать нельзя: копию по null не создают и не убирают.
  bool? _isPersonalForSure(Model model) {
    final myId = _repo.myId;
    if (myId == null) return false;
    final domainId = _repo.ancestorIdOf<Domain>(model);
    if (domainId != null) return _domain(domainId)?.isPersonal;
    final ownerId = _repo.ancestorIdOf<User>(model);
    if (ownerId == null) return null;
    return ownerId == myId;
  }

  /// Чтение из локального хранилища без побочных эффектов `getModel`
  /// (подписки, отложенный синк): сверка читает много, пишет мало.
  T? _localModel<T extends Model>(String id) {
    final item = _repo.localStorage.getItem(id: id);
    return item is T ? item : null;
  }

  Domain? _domain(String id) => _localModel<Domain>(id);
}
