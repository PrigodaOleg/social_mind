import 'dart:async';

import 'package:uuid/uuid.dart';

import 'package:kinnee/notifications/push_notification_service.dart' show PushNotificationService;
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';

// # Публикатор push-интентов: моя модель уехала в облако -> интент получателю.
//
// Архитектурное решение (13.12, взамен серверного диффа моделей): интерпретация
// бизнес-событий и получатели решаются НА КЛИЕНТЕ (тот же принцип, что в
// event_interpreter.dart), релей (domains/push-relay) - модельно-независимый
// насос: интент {targetUid, kind, title, body, data} -> правила получателя ->
// токены -> FCM/RuStore.
//
// Расширение по типам моделей: интерпретатор регистрируется по типу
// ([registerInterpreter]) - новых типов (цели, списки покупок, чаты) не касается
// ни общий цикл, ни поиск домена. Домен-предок находится по цепочке `parents`
// любой глубины (Repository.ancestorIdOf / findAncestor): никакая конкретная
// цепочка типов (Task -> TaskList -> Domain и т.п.) здесь не зашита. Функцию
// релея передеплоивать не нужно.
//
// Тексты интентов - из ARB на языке устройства отправителя (реле передает их
// как есть). Локализация по `kind` на стороне получателя - будущий шаг (см.
// гэп-лист domains/push-relay/README.md).
//
// Источник событий - исходящие модели, успешно синхронизированные с удаленным
// хранилищем (Repository.addOutgoingSyncListener): интент публикуется тогда же,
// когда данные доехали до облака. Fire-and-forget: сбой записи интента не
// влияет на данные (пуш - UX, не транспорт); потерянный пуш не повторяется.
//
// Диф - зеркальный к семантике релея до переделки (state хранил то же самое):
// в памяти держим последнее отправленное состояние задач; создание с
// исполнителем и смена executorId -> task_assigned исполнителю; isCompleted
// false->true -> task_completed участникам и наблюдателям домена; true->false
// (снятие галочки) -> тот же канал task_completed с текстом «задача снова в
// работе» тем же адресатам (kind не различаем: тап по уведомлению ведет к
// задаче, грубые правила и релей на вариант не смотрят). Актор себе
// ничего не отправляет.
class PushIntentPublisher {
  PushIntentPublisher(this._repo, {AppLocalizations? strings})
      : _strings = strings ?? PushNotificationService.strings {
    _subscriberId = _repo.addOutgoingSyncListener(_onOutgoingSynced);
    registerInterpreter<Task>(_interpretTask);
  }

  final Repository _repo;
  late final int _subscriberId;
  final Uuid _uuid = const Uuid();

  /// Локализация отправителя: тексты интентов составляются на ней.
  final AppLocalizations _strings;

  /// Интерпретаторы исходящих изменений по типу модели.
  final Map<Type, void Function(Model model)> _interpreters = {};

  /// Последнее отправленное состояние задач (taskId -> {executorId,
  /// isCompleted}) - база дифа, устойчивая к частым правкам одной модели.
  final Map<String, _SyncedTaskState> _taskStates = {};

  /// Контекст текущей пачки исходящих моделей: действителен ТОЛЬКО внутри
  /// вызова интерпретатора (синхронного), между пачками значения устаревают.
  String _myId = '';
  String? _actorName;

  /// Зарегистрировать интерпретатор исходящих моделей типа [T]: он вызывается
  /// для каждой синкнутой модели этого типа. Диспетчер - по точному
  /// `runtimeType` (подклассы отдельно не ловятся); повторная регистрация
  /// того же типа заменяет прежний интерпретатор, в том числе встроенный
  /// для [Task]. Внутри вызова доступны [currentMyId], [currentActorName],
  /// [publishIntent], [domainOf], [domainIdOf], [domainAudience].
  /// Исключение в интерпретаторе логируется и не рвет конвейер синка.
  void registerInterpreter<T extends Model>(void Function(T model) interpreter) {
    _interpreters[T] = (model) => interpreter(model as T);
  }

  void dispose() {
    _repo.removeOutgoingSyncListener(_subscriberId);
  }

  void _onOutgoingSynced(List<Model> models) {
    final myId = _repo.myId;
    if (myId == null || myId.isEmpty) return;
    _myId = myId;
    _actorName = _userName(myId);

    for (final model in models) {
      final interpret = _interpreters[model.runtimeType];
      if (interpret == null) continue;
      try {
        interpret(model);
      } catch (e) {
        // Слушатели исходящего синка вызываются в общем цикле репозитория:
        // исключение здесь оборвало бы очистку очереди и входящий синк. Пуш -
        // UX, не путь данных: логируем и идем дальше.
        alphaLog('push.interpreter.failed', status: model.runtimeType.toString(), error: e);
      }
    }
  }

  /// id актора текущей пачки (действителен внутри вызова интерпретатора).
  String get currentMyId => _myId;

  /// Отображаемое имя актора текущей пачки (действительно внутри вызова
  /// интерпретатора), null - неизвестно.
  String? get currentActorName => _actorName;

  /// Участники и наблюдатели домена-предка модели, кроме [except]. Актор
  /// включается всегда в кандидаты, поэтому в личном домене выполненная задача
  /// уведомляет участников.
  List<String> domainAudience(Model model, {required String except}) {
    final domain = domainOf(model);
    if (domain == null) return const [];
    return {...domain.participantsIds, ...domain.observersIds}
        .where((id) => id.isNotEmpty && id != except)
        .toList();
  }

  /// Домен-предок модели (по цепочке parents любой глубины), если подгружен.
  Domain? domainOf(Model model) => _repo.findAncestor<Domain>(model);

  /// id домена-предка модели; '' - если домена нет. Сам домен может быть и не
  /// подгружен локально - id берется из объявленного типа связи.
  String domainIdOf(Model model) => _repo.ancestorIdOf<Domain>(model) ?? '';

  // # Задачи

  void _interpretTask(Task model) {
    // Маскированная копия «Занят» (экспонирование личной задачи в общий
    // домен) событием не является: интенты по ней не публикуются.
    if (model.isExpositionCopy) return;
    final myId = _myId;
    final actorName = _actorName;
    final prev = _taskStates[model.id];
    final wasCompleted = prev?.isCompleted ?? false;
    // Лениво: поиск предка нужен, только когда публикуем интент.
    late final domainId = domainIdOf(model);
    // Список задач-предок: тап получателя ведёт прямо в список с задачей
    // (highlightTaskId в маршруте), без обратного поиска предка на устройстве
    // получателя - список мог ещё не доехать. Интент кладёт его при наличии
    // (объявленная связь parents), релей передаёт data как есть.
    late final taskListId = _repo.ancestorIdOf<TaskList>(model) ?? '';

    // Назначение: пустой executorId - снятие, уведомлений не порождает.
    // Себе - не шлем (и не запоминаем как "уведомленных" - смена на себя
    // и обратно к другому должна сработать).
    final executorId = model.executorId;
    if (executorId.isNotEmpty &&
        executorId != myId &&
        executorId != (prev?.executorId ?? '')) {
      publishIntent(
        targetUid: executorId,
        kind: 'task_assigned',
        title: model.title,
        body: actorName != null
            ? _strings.pushTaskAssignedBody(actorName)
            : _strings.pushTaskAssignedNoActor,
        data: {
          'modelId': model.id,
          'domainId': domainId,
          'actorId': myId,
          'taskListId': taskListId,
        },
      );
    }

    // Выполнение: false->true; созданная сразу выполненной - уведомляем
    // (зеркалит прежнюю семантику релея и локальный интерпретатор).
    if (!wasCompleted && model.isCompleted) {
      final body = actorName != null
          ? _strings.pushTaskCompletedBody(actorName)
          : _strings.pushTaskCompletedNoActor;
      for (final uid in domainAudience(model, except: myId)) {
        publishIntent(
          targetUid: uid,
          kind: 'task_completed',
          title: model.title,
          body: body,
          data: {
            'modelId': model.id,
            'domainId': domainId,
            'actorId': myId,
            'taskListId': taskListId,
          },
        );
      }
    }

    // Снятие выполнения: true->false - задача снова в работе. Тот же канал
    // task_completed (kind не различаем: тап ведет к задаче, грубые правила
    // и релей на вариант не смотрят), отличается текстом. Созданная сразу
    // невыполненной (wasCompleted=false) событием не является.
    if (wasCompleted && !model.isCompleted) {
      final body = actorName != null
          ? _strings.pushTaskUncompletedBody(actorName)
          : _strings.pushTaskUncompletedNoActor;
      for (final uid in domainAudience(model, except: myId)) {
        publishIntent(
          targetUid: uid,
          kind: 'task_completed',
          title: model.title,
          body: body,
          data: {
            'modelId': model.id,
            'domainId': domainId,
            'actorId': myId,
            'taskListId': taskListId,
          },
        );
      }
    }

    _taskStates[model.id] = _SyncedTaskState(
      executorId: executorId,
      isCompleted: model.isCompleted,
    );
  }

  String? _userName(String userId) {
    final user = _repo.getModel<User>(userId, null);
    if (user == null) return null;
    if (user.firstName.isNotEmpty || user.lastName.isNotEmpty) {
      return [user.firstName, user.lastName].where((s) => s.isNotEmpty).join(' ');
    }
    return user.name;
  }

  /// Опубликовать интент (fire-and-forget) во все подключенные хранилища -
  /// релей читает свою базу, интент должен быть в каждой, как coarseRules в
  /// publishCoarseRules. Не ждем: пуш - не путь данных (local-first); сбой
  /// одного хранилища не должен ломать остальные.
  void publishIntent({
    required String targetUid,
    required String kind,
    required String title,
    required String body,
    required Map<String, String> data,
  }) {
    final json = {
      'targetUid': targetUid,
      'kind': kind,
      'title': title,
      'body': body,
      'data': data,
    };
    for (final entry in _repo.connectedStorages.entries) {
      // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10).
      if (_repo.isStorageSchemaLocked(entry.value)) continue;
      unawaited(
        entry.value.saveRaw('push_intents/${_uuid.v4()}', json).catchError((_) => false),
      );
    }
  }
}

class _SyncedTaskState {
  const _SyncedTaskState({required this.executorId, required this.isCompleted});
  final String executorId;
  final bool isCompleted;
}
