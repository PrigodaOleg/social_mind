/// Контекст оценки слота: результат обхода графа моделей.
library;

import 'package:kinnee/repository/models/models.dart';

/// Режим работы движка.
enum TimelineMode {
  /// Личный фокус: свои schedulable-ноды и свои состояния.
  personalFocus,

  /// Общий вид Домена: события участников + расшаренные состояния.
  domainOverview,
}

/// Результат обхода графа для выбранного режима.
class ResolvedContext {
  ResolvedContext({
    required this.mode,
    required this.focusUserId,
    required this.domainIds,
    required this.schedulables,
    required this.states,
    required this.geoNodes,
    required this.usersById,
    required this.domainsById,
  });

  final TimelineMode mode;

  /// id пользователя, чей таймлайн открыт.
  final String focusUserId;

  /// Домены, контекст которых учитывается (в режиме domainOverview - один).
  final Set<String> domainIds;

  /// Все Schedulable-ноды с ненулевым пересечением с окном движения.
  final List<SchedulableRef> schedulables;

  /// Все видимые ContextStateNode (свои + расшаренные в учитываемые домены).
  final List<ContextStateNode> states;

  /// GeoTagged-ноды (например, задачи «купить по пути»).
  final List<GeoNodeRef> geoNodes;

  final Map<String, User> usersById;
  final Map<String, Domain> domainsById;

  /// Домены, в которые focus user расшарил свои состояния.
  Set<String> get focusSharedDomainIds => domainIds;
}

/// Тип, который связь с пользователем объявляет в `parents` (по нему
/// `SchedulableRef.threadUserIds` узнаёт «расшарённую» нить — та же связь,
/// что проверяет `SchedulableRef.onThread`).
const _userLinkType = 'User';

/// Универсальная ссылка на schedulable-ноду: сохраняет доступ и к mixin-членам
/// (timeRange, prepBuffer...), и к модели (title, id, participantIds).
class SchedulableRef {
  SchedulableRef(
    this.model, {
    String ownerUserId = '',
    Set<String> domainIds = const {},
    bool fromDomainCluster = false,
    String executorId = '',
  })  : ownerUserId = ownerUserId,
        domainIds = domainIds,
        fromDomainCluster = fromDomainCluster,
        executorId = executorId;

  factory SchedulableRef.of(
    Model model, {
    String? ownerUserId,
    Set<String> domainIds = const {},
    bool fromDomainCluster = false,
    String executorId = '',
  }) {
    return SchedulableRef(
      model,
      ownerUserId: ownerUserId ?? '',
      domainIds: domainIds,
      fromDomainCluster: fromDomainCluster,
      executorId: executorId,
    );
  }

  /// Модель, реализующая Schedulable.
  final Model model;

  /// id пользователя, в чьём контексте найдена нода (для GroupMood).
  final String ownerUserId;

  /// Домены-предки ноды на любой глубине (Домен → Список → Задача), по типу,
  /// объявленному в самой связи. Пусто, если домена нет или промежуточные
  /// предки ещё не пришли с синком.
  final Set<String> domainIds;

  /// Нода собрана из кластера домена, а не из children пользователя.
  final bool fromDomainCluster;

  /// Исполнитель дела (см. [Schedulable.executorId]); '' - дела без
  /// исполнителя и события.
  final String executorId;

  /// Те, чьё это дело: исполнитель, если назван, иначе участники; пусто -
  /// дело общее.
  ///
  /// Исполнитель важнее списка участников: шторка назначения прежде
  /// добавляла нового исполнителя к прежним (участники накапливались), и
  /// задача с одним исполнителем стояла «парной» в двух колонках.
  List<String> get owners =>
      executorId.isNotEmpty ? [executorId] : participantIds;

  /// «Нужен исполнитель»: дело домена можно поручить, исполнитель не
  /// назван, а время уже стоит — к началу нужен кто-то. На таймлайне такое
  /// дело рисуется броско, янтарем статусной палитры. Копии экспонирования
  /// не считаются: у них исполнитель стёрт маскировкой. Дело без времени
  /// сюда не попадает — необработанное, на таймлайне его нет.
  bool get needsExecutor =>
      fromDomainCluster &&
      asSchedulable.isAssignable &&
      !asSchedulable.isExpositionCopy &&
      executorId.isEmpty &&
      timeRange != null;

  /// У ноды домена названы хозяева ([owners]) — она их: в групповом виде
  /// стоит только на их нитях, на личном таймлайне показывается только им.
  /// Нода без хозяев — общая для домена: видна всем, как и раньше.
  bool get isAssigned => fromDomainCluster && owners.isNotEmpty;

  /// Нода стоит на нити [userId] в групповом виде: своя — на нити владельца
  /// контекста, расшарённая — на нити того, с кем связана, общая — на нити
  /// каждого участника; нода домена с хозяевами — только на нитях хозяев
  /// (зритель не занят чужой задачей).
  bool onThread(String userId) {
    if (isAssigned) return owners.contains(userId);
    return ownerUserId == userId ||
        model.parents[userId] != null ||
        participantIds.contains(userId);
  }

  /// Все нити, на которых нода рисуется: её карточки видны вместе только
  /// на них («раздвижка» под карточку). Совпадает с [onThread].
  Set<String> threadUserIds() {
    if (isAssigned) return {...owners};
    return {
      ownerUserId,
      ...participantIds,
      for (final entry in model.parents.entries)
        if (entry.value == _userLinkType) entry.key,
    };
  }

  Schedulable get asSchedulable => model as Schedulable;

  TimeRange? get timeRange => asSchedulable.timeRange;
  TimeBuffer? get prepBuffer => asSchedulable.prepBuffer;
  Duration get recoveryDuration => asSchedulable.recoveryDuration;
  List<String> get participantIds => asSchedulable.participantIds;

  /// Полное занятое окно: событие + prep + recovery.
  TimeRange get occupiedRange => asSchedulable.occupiedRange;

  bool overlapsWith(TimeRange other) {
    final tr = timeRange;
    if (tr == null) return false;
    return occupiedRange.overlaps(other);
  }

  bool get inBacklog => timeRange == null;
}

/// Универсальная ссылка на гео-ноду.
class GeoNodeRef {
  GeoNodeRef(this.model, {this.ownerUserId = ''});

  final Model model;
  final String ownerUserId;

  GeoTagged get asGeo => model as GeoTagged;

  GeoPoint? get point => asGeo.geoPoint;
  double get radius => asGeo.geoRadiusMeters;
  bool get hasGeo => asGeo.hasGeo;
}

/// Обход графа: собирает из User/Domain ноды, реализующие нужные
/// capability-интерфейсы. Ядро работает только с capability-типами
/// (Schedulable, ContextStateNode, GeoTagged), поэтому новые модели и
/// новые типы состояний подхватываются без изменения этого кода.
class GraphResolver {
  GraphResolver(this._getModel);

  /// Тип, который связь с доменом объявляет в `parents` (по нему
  /// [`_ancestorDomainIds`] узнаёт домен-предок — тот же признак, что у
  /// `Repository.ancestorIdOf`).
  static const _domainLinkType = 'Domain';

  /// Функция доступа к моделям графа (обычно repository.getModel<Model>).
  final T? Function<T extends Model>(String id) _getModel;

  /// Домены-предки по id ноды - кэш одного [resolve].
  final Map<String, Set<String>> _domainAncestorIds = {};

  /// Прямые children пользователя на текущий [resolve]: нода, прилинкованная
  /// ко мне напрямую, - своя, даже если лежит и в кластере домена.
  Set<String> _ownNodeIds = const {};

  /// Режим текущего [resolve] - флаги спуска в домены из корневого обхода.
  bool _personalMode = false;
  String? _overviewDomainId;

  /// Собирает контекст для режима [mode].
  ///
  /// [window] ограничивает выборку schedulable-нод (обычно видимый день);
  /// states/geo собираются без ограничения по времени - фильтрует движок.
  ResolvedContext resolve({
    required TimelineMode mode,
    required String focusUserId,
    String? domainId,
    TimeRange? window,
  }) {
    final domains = <String, Domain>{};
    final users = <String, User>{};
    // Кэш доменов-предков живёт один resolve: модели между сборками меняются.
    _domainAncestorIds.clear();
    final me = _getModel<User>(focusUserId);
    if (me != null) users[me.id] = me;
    // Флаги спуска в кластеры доменов из корневого обхода (children
    // пользователя): личный день - только свои дела; в виде домена кластер
    // страницы собирается как доменный, прочие домены - как мои ноды.
    _ownNodeIds = me?.children.keys.toSet() ?? <String>{};
    _personalMode = mode == TimelineMode.personalFocus;
    _overviewDomainId =
        mode == TimelineMode.domainOverview ? domainId : null;

    // Домены пользователя (или конкретный домен в режиме overview).
    final domainIds = <String>{};
    if (mode == TimelineMode.domainOverview && domainId != null) {
      domainIds.add(domainId);
      final d = _getModel<Domain>(domainId);
      if (d != null) domains[d.id] = d;
    } else {
      for (final id in me?.domainsIds ?? <String>[]) {
        final d = _getModel<Domain>(id);
        if (d != null) {
          domains[d.id] = d;
          domainIds.add(d.id);
        }
      }
      // Домены, слинкованные через children: реальное создание домена
      // (Model.linkTo) проставляет children + parents и НЕ трогает
      // domainsIds - без этого «сводный день» на реальном пользователе
      // не видел ни домена, ни его задач (демо-граф ссылали руками).
      for (final entry in me?.children.entries ??
          const <MapEntry<String, String>>[]) {
        if (entry.value != 'Domain' || domains.containsKey(entry.key)) {
          continue;
        }
        final d = _getModel<Domain>(entry.key);
        if (d != null) {
          domains[d.id] = d;
          domainIds.add(d.id);
        }
      }
    }

    // Дедупликация: одна и та же нода может лежать и в children пользователя,
    // и в children домена (штатная связка «событие домена») - в выборке
    // остаётся первое вхождение.
    String idOf(Object? ref) => switch (ref) {
          SchedulableRef r => r.model.id,
          GeoNodeRef r => r.model.id,
          ContextStateNode r => r.id,
          _ => '',
        };
    final schedulables = <SchedulableRef>[];
    final geoNodes = <GeoNodeRef>[];
    final states = <ContextStateNode>[];
    void dedup(List list) {
      final seen = <String>{};
      list.retainWhere((item) {
        final id = idOf(item);
        if (id.isEmpty) return true;
        return seen.add(id);
      });
    }

    // Свои ноды: children пользователя.
    _collectFromChildren(
      me?.children,
      ownerUserId: focusUserId,
      schedulables: schedulables,
      geoNodes: geoNodes,
      states: states,
      users: users,
      domains: domains,
      window: window,
    );

    // В личном режиме события могут лежать в children доменов (без прямой
    // ссылки на пользователя) - «сводный день» собирает расписание из ВСЕХ
    // своих доменов, а не только из нод, прилинкованных к User.children.
    // Личный день - только свои дела: задача домена, назначенная другим,
    // моё время не занимает (в виде домена она видна всем участникам).
    if (mode == TimelineMode.personalFocus) {
      for (final domainId in domainIds) {
        final domain = domains[domainId];
        if (domain == null) continue;
        _collectFromChildren(
          domain.children,
          ownerUserId: focusUserId,
          schedulables: schedulables,
          geoNodes: geoNodes,
          states: states,
          users: users,
          domains: domains,
          window: window,
          fromDomainCluster: true,
          onlyMine: true,
        );
      }
    }

    // В режиме overview: ноды участников домена и расшаренные состояния.
    if (mode == TimelineMode.domainOverview) {
      for (final domainId in domainIds) {
        final domain = domains[domainId];
        if (domain == null) continue;
        _collectDomainNodes(
          domain: domain,
          focusUserId: focusUserId,
          users: users,
          domains: domains,
          schedulables: schedulables,
          geoNodes: geoNodes,
          states: states,
          window: window,
        );
      }
    }

    dedup(schedulables);
    dedup(geoNodes);
    dedup(states);

    return ResolvedContext(
      mode: mode,
      focusUserId: focusUserId,
      domainIds: domainIds,
      schedulables: schedulables,
      states: states,
      geoNodes: geoNodes,
      usersById: users,
      domainsById: domains,
    );
  }

  void _collectDomainNodes({
    required Domain domain,
    required String focusUserId,
    required Map<String, User> users,
    required Map<String, Domain> domains,
    required List<SchedulableRef> schedulables,
    required List<GeoNodeRef> geoNodes,
    required List<ContextStateNode> states,
    required TimeRange? window,
  }) {
    // События и списки задач, прилинкованные к домену, и маскированные
    // копии участников (профили, расшаренные статусы, «Занят» личных дел).
    _collectFromChildren(
      domain.children,
      ownerUserId: focusUserId,
      schedulables: schedulables,
      geoNodes: geoNodes,
      states: states,
      users: users,
      domains: domains,
      window: window,
      othersCopies: true,
      fromDomainCluster: true,
    );

    // Участники: их User-модели приватны (экспонирование) - в граф экрана
    // лежат карточки из профилей-копий (id + имя). Всё, что участник
    // показывает домену, лежит в кластере домена и собрано выше; в children
    // чужой User-модели не заглядываем (там личные списки и контакты).
  }

  void _collectFromChildren(
    Map<String, String>? children, {
    required String ownerUserId,
    required List<SchedulableRef> schedulables,
    required List<GeoNodeRef> geoNodes,
    required List<ContextStateNode> states,
    required Map<String, User> users,
    required Map<String, Domain> domains,
    required TimeRange? window,
    bool Function(ContextStateNode)? visibleStateFilter,
    bool othersCopies = false,
    bool fromDomainCluster = false,
    bool onlyMine = false,
  }) {
    if (children == null) return;
    for (final id in children.keys) {
      final model = _getModel<Model>(id);
      if (model == null) continue;
      _collectModel(
        model,
        ownerUserId: ownerUserId,
        schedulables: schedulables,
        geoNodes: geoNodes,
        states: states,
        users: users,
        domains: domains,
        window: window,
        visibleStateFilter: visibleStateFilter,
        othersCopies: othersCopies,
        fromDomainCluster: fromDomainCluster,
        onlyMine: onlyMine,
        depth: 0,
      );
    }
  }

  /// Рекурсивный спуск по children (с защитой от циклов и на глубину 3 -
  /// User/Domain -> списки/состояния -> задачи/подсписки).
  void _collectModel(
    Model model, {
    required String ownerUserId,
    required List<SchedulableRef> schedulables,
    required List<GeoNodeRef> geoNodes,
    required List<ContextStateNode> states,
    required Map<String, User> users,
    required Map<String, Domain> domains,
    required TimeRange? window,
    required int depth,
    bool Function(ContextStateNode)? visibleStateFilter,
    bool othersCopies = false,
    bool fromDomainCluster = false,
    bool onlyMine = false,
  }) {
    if (depth > 3) return;
    final intoDomain = model is Domain;
    if (intoDomain) {
      domains[model.id] = model;
      // Не спускаемся в другие домены: их контекст собирается отдельно.
      if (depth > 0) return;
    }
    if (model is User) {
      users[model.id] = model;
      // Спуск в детей пользователя запрещаем (иначе соберём весь мир) —
      // детей пользователя проходим только из корневого вызова.
      if (depth > 0) return;
    }

    // Профиль участника домена (маскированная копия чужой User-модели):
    // карточка id + имя - материал группового вида (на личной странице
    // users содержит только меня). Настоящая User-модель в users не
    // попадает - её читает только владелец; putIfAbsent не затирает мой
    // реальный User.
    if (model is MemberProfile) {
      if (othersCopies) users.putIfAbsent(model.userId, () => model.toUserCard());
      return;
    }

    // States.
    if (model is ContextStateNode) {
      // Свою маскированную копию пропускаем: в групповом виде моя нить
      // строится из оригиналов (me.children), копия в домене - для других.
      if (model.isExpositionCopy && model.ownerId == ownerUserId) return;
      if (visibleStateFilter == null || visibleStateFilter(model)) {
        states.add(model);
      }
      // Состояния - листья.
      return;
    }

    // Маскированная копия «Занят»: свою пропускаем всегда (моя нить
    // строится из оригиналов личных задач, копия в домене - для других);
    // чужую собираем только для группового вида - в личном расписании
    // чужая занятость не показывается.
    if (model is Schedulable && model.isExpositionCopy) {
      // Просроченную копию не показываем: срок действия ей ставит автор.
      if (model.participantIds.contains(ownerUserId) ||
          !othersCopies ||
          model.isExpiredCopy) {
        return;
      }
    }

    // Schedulable и Geo. Владелец у чужой копии «Занят» - тот, кого она
    // описывает: экран относит ноду к нити по ownerUserId, и с владельцем
    // «фокусный пользователь» чужая занятость вставала бы и на мою нить.
    if (model is Schedulable) {
      final busyCopy = model.isExpositionCopy && model.participantIds.isNotEmpty;
      // Своя нода (прямая связь с пользователем) не становится нодой домена,
      // даже если лежит и в его кластере: «ужин» демо-графа и события «+»
      // линкованы в оба места, их нити прежние - моя + участники.
      final domainNode = fromDomainCluster &&
          !_ownNodeIds.contains(model.id) &&
          !model.parents.containsKey(ownerUserId);
      final ref = SchedulableRef.of(
        model,
        ownerUserId: busyCopy ? model.participantIds.first : ownerUserId,
        domainIds: _ancestorDomainIds(model),
        fromDomainCluster: domainNode,
        executorId: model.executorId,
      );
      // Личный день - только свои дела: нода домена, у которой хозяева
      // (SchedulableRef.owners), а меня среди них нет, в нём не рисуется и
      // не занимает времени. Нода без хозяев - общая для домена, остаётся
      // в сводном дне.
      final assignedToOther =
          onlyMine && ref.isAssigned && !ref.owners.contains(ownerUserId);
      // Нода без времени - необработанная (или ещё не спланированная): на
      // таймлайне её нет при любом окне; для вставки в окно её отдаёт
      // отдельный метод (collectBacklog).
      if (!assignedToOther &&
          !ref.inBacklog &&
          (window == null || ref.overlapsWith(window))) {
        schedulables.add(ref);
      }
    }
    if (model is GeoTagged && model.hasGeo) {
      geoNodes.add(GeoNodeRef(model, ownerUserId: ownerUserId));
    }

    // Рекурсия по детям списков (TaskList -> Task). Задачи списка читаем
    // и из карты [TaskList.tasks]: UI-создание (addTask) пишет tasks +
    // task.parents, но НЕ children — по children лежат только задачи,
    // слинкованные вручную (демо-граф).
    // Домен на верхнем уровне (children пользователя): в его кластер
    // спускаемся с флагами режима - те же, что у обхода доменов в resolve.
    final pageDomain = intoDomain && model.id == _overviewDomainId;
    final childIds = <String>[
      ...model.children.keys,
      if (model is TaskList) ...model.tasks.keys,
    ];
    for (final childId in childIds) {
      final child = _getModel<Model>(childId);
      if (child == null) continue;
      _collectModel(
        child,
        ownerUserId: ownerUserId,
        schedulables: schedulables,
        geoNodes: geoNodes,
        states: states,
        users: users,
        domains: domains,
        window: window,
        depth: depth + 1,
        visibleStateFilter: visibleStateFilter,
        othersCopies: othersCopies || pageDomain,
        fromDomainCluster:
            fromDomainCluster || (intoDomain && (_personalMode || pageDomain)),
        onlyMine: onlyMine || (intoDomain && _personalMode),
      );
    }
  }

  /// Домены-предки ноды на любой глубине: поиск в ширину по `parents` по
  /// типу, объявленному в самой связи (та же логика, что у
  /// `Repository.ancestorIdOf`, но через [_getModel] - чистый слой не
  /// зависит от Repository). Промежуточные предки, не пришедшие с синком,
  /// пропускаются: нода без найденного домена остаётся маской.
  Set<String> _ancestorDomainIds(Model model) {
    final cached = _domainAncestorIds[model.id];
    if (cached != null) return cached;
    final wantedType = _domainLinkType;
    final found = <String>{};
    final visited = <String>{model.id};
    var frontier = <Model>[model];
    for (var depth = 0; depth < 4 && frontier.isNotEmpty; depth++) {
      final next = <Model>[];
      for (final current in frontier) {
        for (final entry in current.parents.entries) {
          if (entry.value == wantedType) {
            found.add(entry.key);
            continue;
          }
          if (!visited.add(entry.key)) continue;
          final parent = _getModel<Model>(entry.key);
          if (parent != null) next.add(parent);
        }
      }
      frontier = next;
    }
    return _domainAncestorIds[model.id] = Set<String>.unmodifiable(found);
  }

  /// Все backlog-ноды (timeRange == null), пригодные для вставки в слоты:
  /// задачи списков пользователя и прилинкованных доменов.
  List<SchedulableRef> collectBacklog({
    required String focusUserId,
    Set<String>? domainIds,
  }) {
    final backlog = <SchedulableRef>[];
    final seen = <String>{};
    final me = _getModel<User>(focusUserId);
    void push(SchedulableRef ref) {
      if (seen.add(ref.model.id)) backlog.add(ref);
    }

    void scanChildren(Map<String, String>? children, String ownerUserId) {
      if (children == null) return;
      for (final id in children.keys) {
        final model = _getModel<Model>(id);
        if (model == null) continue;
        if (model is Schedulable && model.inBacklog) {
          push(SchedulableRef.of(model, ownerUserId: ownerUserId));
        }
        // Внутрь списков - за задачами. Карта [TaskList.tasks] - основной
        // путь (его же использует TimelineBloc._collect): UI-создание
        // (addTask) заполняет tasks + task.parents, но НЕ children -
        // чтение children находило только задачи, слинкованные вручную
        // (демо-граф), и шторка «Вставить в окно» на реальных данных
        // показывала «Подходящих задач из бэклога нет».
        if (model is TaskList) {
          for (final taskId in model.tasks.keys) {
            final task = _getModel<Model>(taskId);
            if (task is Schedulable && task.inBacklog) {
              push(SchedulableRef.of(task, ownerUserId: ownerUserId));
            }
          }
        }
        // Внутрь домена: список задач лежит домен -> список -> задача.
        if (model is Domain) {
          scanChildren(model.children, ownerUserId);
        }
      }
    }

    scanChildren(me?.children, focusUserId);
    for (final domainId in domainIds ?? me?.domainsIds ?? <String>[]) {
      final domain = _getModel<Domain>(domainId);
      if (domain != null) scanChildren(domain.children, focusUserId);
    }
    return backlog;
  }
}
