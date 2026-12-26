part of 'models.dart';

// ---------------------------------------------------------------------------
// Value-объекты графовой модели таймлайна.
//
// Специально не зависят от Flutter (models.dart - чистый Dart-слой):
// вместо material DateTimeRange используется собственный TimeRange,
// а визуальные подсказки состояний хранят ARGB-целое, а не Color.
// ---------------------------------------------------------------------------

/// Интервал времени [start, end). `null`-интервалы означают «вне времени»
/// (например, задача в бэклоге).
class TimeRange {
  TimeRange({required this.start, required this.end});

  static TimeRange? fromJson(dynamic json) {
    if (json is! Map) return null;
    final start = DateTime.tryParse(json['start']?.toString() ?? '');
    final end = DateTime.tryParse(json['end']?.toString() ?? '');
    if (start == null || end == null || !end.isAfter(start)) return null;
    return TimeRange(start: start, end: end);
  }

  final DateTime start;
  final DateTime end;

  Duration get duration => end.difference(start);

  bool overlaps(TimeRange other) =>
      start.isBefore(other.end) && other.start.isBefore(end);

  bool contains(DateTime moment) =>
      !moment.isBefore(start) && moment.isBefore(end);

  Map<String, dynamic> toJson() => {
        'start': start.toIso8601String(),
        'end': end.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is TimeRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'TimeRange($start -> $end)';
}

/// Точка на карте (гео-привязка задач, маршрутов prep-буферов).
class GeoPoint {
  const GeoPoint({required this.lat, required this.lng, this.label = ''});

  static GeoPoint? fromJson(dynamic json) {
    if (json is! Map) return null;
    final lat = double.tryParse(json['lat']?.toString() ?? '');
    final lng = double.tryParse(json['lng']?.toString() ?? '');
    if (lat == null || lng == null) return null;
    return GeoPoint(lat: lat, lng: lng, label: json['label']?.toString() ?? '');
  }

  final double lat;
  final double lng;
  final String label;

  /// Расстояние по гаверсинусу, метры. Достаточно для радиусов ~500м.
  double distanceTo(GeoPoint other) {
    const earthRadiusM = 6371000.0;
    final dLat = _rad(other.lat - lat);
    final dLng = _rad(other.lng - lng);
    final a = 0.5 -
        0.5 * math.cos(dLat) +
        0.5 * math.cos(_rad(lat)) * math.cos(_rad(other.lat)) * (1 - math.cos(dLng));
    return earthRadiusM * 2 * math.asin(math.sqrt(a.clamp(0.0, 1.0)));
  }

  static double _rad(double deg) => deg * math.pi / 180.0;

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng, 'label': label};

  @override
  bool operator ==(Object other) =>
      other is GeoPoint && other.lat == lat && other.lng == lng;

  @override
  int get hashCode => Object.hash(lat, lng);
}

/// Подготовка перед событием: дорога/сборы. Опционально несёт маршрут
/// `startGeo -> endGeo` (например, «Дорога домой»), к которому движок
/// прикрепляет гео-задачи по пути.
class TimeBuffer {
  const TimeBuffer({
    required this.duration,
    this.startGeo,
    this.endGeo,
    this.routeLabel = '',
  });

  static TimeBuffer? fromJson(dynamic json) {
    if (json is! Map) return null;
    final minutes = ((json['durationMinutes'] ?? 0) as num?)?.toInt() ?? 0;
    if (minutes <= 0) return null;
    return TimeBuffer(
      duration: Duration(minutes: minutes),
      startGeo: GeoPoint.fromJson(json['startGeo']),
      endGeo: GeoPoint.fromJson(json['endGeo']),
      routeLabel: json['routeLabel']?.toString() ?? '',
    );
  }

  final Duration duration;
  final GeoPoint? startGeo;
  final GeoPoint? endGeo;
  final String routeLabel;

  bool get hasRoute => startGeo != null && endGeo != null;

  Map<String, dynamic> toJson() => {
        'durationMinutes': duration.inMinutes,
        'startGeo': startGeo?.toJson(),
        'endGeo': endGeo?.toJson(),
        'routeLabel': routeLabel,
      };
}

/// Как painters рисуют фон состояния: сплошным пятном, штриховкой, точками
/// или полосами.
enum StateVisualPattern { solid, hatch, dots, stripes }

/// Визуальная подсказка состояния для слоёв CustomPainter. Цвет хранится
/// как ARGB-целое, чтобы слой моделей оставался чистым Dart.
class StateVisualHint {
  const StateVisualHint({
    required this.argb,
    required this.pattern,
    this.iconCodePoint = 0,
  });

  static StateVisualHint? fromJson(dynamic json) {
    if (json is! Map) return null;
    final argb = ((json['argb'] ?? 0) as num?)?.toInt() ?? 0;
    if (argb == 0) return null;
    final patternName = json['pattern']?.toString() ?? 'solid';
    StateVisualPattern pattern = StateVisualPattern.solid;
    for (final p in StateVisualPattern.values) {
      if (p.name == patternName) pattern = p;
    }
    return StateVisualHint(
      argb: argb,
      pattern: pattern,
      iconCodePoint: ((json['iconCodePoint'] ?? 0) as num?)?.toInt() ?? 0,
    );
  }

  final int argb;
  final StateVisualPattern pattern;

  /// CodePoint иконки MaterialIcons; 0 - рисуется цветная точка без иконки.
  final int iconCodePoint;

  Map<String, dynamic> toJson() => {
        'argb': argb,
        'pattern': pattern.name,
        'iconCodePoint': iconCodePoint,
      };

  @override
  bool operator ==(Object other) =>
      other is StateVisualHint &&
      other.argb == argb &&
      other.pattern == pattern &&
      other.iconCodePoint == iconCodePoint;

  @override
  int get hashCode => Object.hash(argb, pattern, iconCodePoint);
}

// ---------------------------------------------------------------------------
// Capability-интерфейсы (traits) поверх Model. Ядро движка календаря и
// painters знают только типы миксинов, а не конкретные классы моделей:
// новая модель добавляется наложением нужного миксина без изменения
// существующего кода ядра (Open/Closed).
// ---------------------------------------------------------------------------

/// Политика оповещений слота/домена: фильтрует входящие пуши по текущему
/// срезу таймлайна. Прикрепляется к `Schedulable` (событию, сну) или к
/// `Domain` (базовые правила по часам). Чистый value-объект без связи
/// с Flutter - вердикт доставки считает [NotificationRouterEngine].
enum NotificationMode {
  /// Все уведомления доставляются как обычно.
  allowAll,

  /// Доставляются только уведомления из [allowedDomainIds]/[allowedUserIds].
  whitelistOnly,

  /// Доставляются только «срочные» (при allowUrgentBreakthrough).
  criticalOnly,

  /// Всё в тишину; срочные проходят только при allowUrgentBreakthrough.
  muteAll,
}

/// List-пути политики оповещений в JSON её владельца ([Domain],
/// [Schedulable]): хранилище со словарь-формой списков нормализует их по
/// этому перечню ([ModelFactory.jsonListPaths]).
const kNotificationPolicyListPaths = [
  'notificationPolicy.allowedDomainIds',
  'notificationPolicy.allowedUserIds',
];

class NotificationPolicy {
  const NotificationPolicy({
    this.mode = NotificationMode.allowAll,
    this.allowedDomainIds = const <String>{},
    this.allowedUserIds = const <String>{},
    this.allowUrgentBreakthrough = true,
    this.digestOnFinish = true,
  });

  static NotificationPolicy? fromJson(dynamic json) {
    if (json is! Map) return null;
    NotificationMode mode = NotificationMode.allowAll;
    for (final m in NotificationMode.values) {
      if (m.name == json['mode']) mode = m;
    }
    return NotificationPolicy(
      mode: mode,
      allowedDomainIds: Set<String>.from(json['allowedDomainIds'] ?? const <String>[]),
      allowedUserIds: Set<String>.from(json['allowedUserIds'] ?? const <String>[]),
      allowUrgentBreakthrough: (json['allowUrgentBreakthrough'] ?? true) as bool,
      digestOnFinish: (json['digestOnFinish'] ?? true) as bool,
    );
  }

  final NotificationMode mode;

  /// Домены, чьи уведомления доставляются в режиме whitelistOnly.
  final Set<String> allowedDomainIds;

  /// Люди, чьи уведомления доставляются в режиме whitelistOnly.
  final Set<String> allowedUserIds;

  /// Пропускать ли сообщения с пометкой «Срочно/Важно».
  final bool allowUrgentBreakthrough;

  /// Показать сводку пропущенных тихих уведомлений по окончании слота.
  final bool digestOnFinish;

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        'allowedDomainIds': allowedDomainIds.toList(),
        'allowedUserIds': allowedUserIds.toList(),
        'allowUrgentBreakthrough': allowUrgentBreakthrough,
        'digestOnFinish': digestOnFinish,
      };

  @override
  bool operator ==(Object other) =>
      other is NotificationPolicy &&
      other.mode == mode &&
      {for (final v in other.allowedDomainIds) v}.length == allowedDomainIds.length &&
      allowedDomainIds.every(other.allowedDomainIds.contains) &&
      {for (final v in other.allowedUserIds) v}.length == allowedUserIds.length &&
      allowedUserIds.every(other.allowedUserIds.contains) &&
      other.allowUrgentBreakthrough == allowUrgentBreakthrough &&
      other.digestOnFinish == digestOnFinish;

  @override
  int get hashCode => Object.hash(
        mode,
        Object.hashAllUnordered(allowedDomainIds),
        Object.hashAllUnordered(allowedUserIds),
        allowUrgentBreakthrough,
        digestOnFinish,
      );

  /// Короткая подпись бейджа на карточке (UI).
  String get shortLabel => switch (mode) {
        NotificationMode.muteAll => 'Без уведомлений',
        NotificationMode.criticalOnly => 'Только срочные',
        NotificationMode.whitelistOnly => allowedDomainIds.isEmpty
            ? 'Белый список'
            : 'Белый список (${allowedDomainIds.length})',
        NotificationMode.allowAll => 'Все уведомления',
      };
}

/// Всё, что может отображаться на шкале времени.
///
/// `timeRange == null` - нода в бэклоге (например, нераспределённая `Task`
/// внутри `TaskList`); на канве рисуется только `timeRange != null`.
mixin Schedulable on Model {
  /// List-пути формы JSON, вносимые примесью (см. [ModelFactory.jsonListPaths]):
  /// класс-владелец берёт их в свой `jsonListPaths`.
  static const jsonListPaths = [
    'participantIds',
    ...kNotificationPolicyListPaths,
  ];

  /// null - элемент находится в бэклоге.
  TimeRange? timeRange;

  /// Дорога/сборы перед началом, с опциональным маршрутом.
  TimeBuffer? prepBuffer;

  /// Время восстановления после события.
  Duration recoveryDuration = Duration.zero;

  /// Участники КОНКРЕТНОЙ задачи/события (ids моделей User/projections) -
  /// кто задействован в этом слоте. Не путать с `Domain.participantsIds`:
  /// те - участники домена целиком.
  List<String> participantIds = <String>[];

  /// Исполнитель дела - тот, кто делает его один (задаёт `Task`); '' - дело
  /// общее или без исполнителя. Пока исполнитель назван, нити группового вида
  /// и личный день следуют ему, а не списку участников.
  String get executorId => '';

  /// Дело, которое можно поручить (задаёт `Task`; у событий исполнителя
  /// нет). Вместе с [executorId] и временем даёт три состояния дела на
  /// таймлайне: исполнитель назван - его нить; не назван, а время стоит -
  /// «нужен исполнитель»; нет ни того, ни другого - необработанное, на
  /// таймлайне его нет.
  bool get isAssignable => false;

  /// Метка категории для приватности: событие из другого домена в групповом
  /// виде показывается как «Занят • <categoryLabel>» вместо деталей.
  /// Пустая строка - полная приватность («Занят • Личное время»).
  String categoryLabel = '';

  /// Политика оповещений слота; null - действует политика домена/по умолчанию.
  NotificationPolicy? notificationPolicy;

  /// id оригинала у маскированной копии «Занят» (экспонирование личной
  /// задачи/события в общий домен: период и категория, без названия); ''
  /// у оригинала и у обычных задач общего домена.
  String sourceId = '';

  /// Срок действия маскированной копии «Занят» (только у копии). Ставит
  /// автор при экспонировании (по умолчанию - конец дела плюс месяц) и сам
  /// её подчищает; просроченные копии участников, которые их не убрали,
  /// удаляет сборщик мусора администратора домена. Читатели просроченную
  /// копию не показывают.
  DateTime? copyExpiresAt;

  bool get isExpiredCopy =>
      isExpositionCopy &&
      copyExpiresAt != null &&
      DateTime.now().isAfter(copyExpiresAt!);

  /// Это маскированная копия, экспонированная в домен (не оригинал):
  /// событием не является - пуши и локальные уведомления по ней не создаются.
  bool get isExpositionCopy => sourceId.isNotEmpty;

  bool get inBacklog => timeRange == null;

  /// Полное занятое окно: событие + prepBuffer + восстановление.
  ///
  /// Для ноды без timeRange (бэклог) окно не определено - пустой интервал
  /// в нуле, чтобы UI/движок могли безопасно читать occupiedRange без
  /// null-check'ей (бэклог-задачи приходят из GraphResolver.collectBacklog).
  TimeRange get occupiedRange {
    final base = timeRange;
    if (base == null) {
      final zero = DateTime.fromMillisecondsSinceEpoch(0);
      return TimeRange(start: zero, end: zero);
    }
    return TimeRange(
      start: base.start.subtract(prepBuffer?.duration ?? Duration.zero),
      end: base.end.add(recoveryDuration),
    );
  }

  Map<String, dynamic> schedulableToJson() => {
        'timeRange': timeRange?.toJson(),
        'prepBuffer': prepBuffer?.toJson(),
        'recoveryMinutes': recoveryDuration.inMinutes,
        'participantIds': participantIds,
        'categoryLabel': categoryLabel,
        'notificationPolicy': notificationPolicy?.toJson(),
        'sourceId': sourceId,
        'copyExpiresAt': copyExpiresAt?.toIso8601String(),
      };

  void readSchedulableFromJson(Map<String, dynamic> json) {
    timeRange = TimeRange.fromJson(json['timeRange']);
    prepBuffer = TimeBuffer.fromJson(json['prepBuffer']);
    recoveryDuration =
        Duration(minutes: ((json['recoveryMinutes'] ?? 0) as num?)?.toInt() ?? 0);
    participantIds =
        List<String>.from(json['participantIds'] ?? const <String>[]);
    categoryLabel = json['categoryLabel']?.toString() ?? '';
    notificationPolicy = NotificationPolicy.fromJson(json['notificationPolicy']);
    sourceId = json['sourceId']?.toString() ?? '';
    copyExpiresAt = DateTime.tryParse(json['copyExpiresAt']?.toString() ?? '');
  }
}

/// Гео-привязка: задача срабатывает в точке или по пути.
mixin GeoTagged on Model {
  GeoPoint? geoPoint;

  /// Радиус срабатывания в метрах.
  double geoRadiusMeters = 500;

  bool get hasGeo => geoPoint != null;

  bool isNear(GeoPoint point, {double extraMeters = 0}) =>
      geoPoint != null &&
      geoPoint!.distanceTo(point) <= geoRadiusMeters + extraMeters;

  Map<String, dynamic> geoToJson() => {
        'geo': geoPoint?.toJson(),
        'geoRadiusMeters': geoRadiusMeters,
      };

  void readGeoFromJson(Map<String, dynamic> json) {
    geoPoint = GeoPoint.fromJson(json['geo']);
    geoRadiusMeters = ((json['geoRadiusMeters'] ?? 500) as num?)?.toDouble() ?? 500;
  }
}

// ---------------------------------------------------------------------------
// Модели состояний и контекста.
//
// ЭКСПОНИРОВАНИЕ (см. Exposition в repository/exposition.dart): пользователь
// создаёт любые свои модели (в том числе статусы) и делится с доменами их
// МАСКИРОВАННЫМИ копиями — подмножеством полей, которое он готов показать.
// Оригинал всегда лежит в приватном кластере владельца; в кластер домена
// кладётся отдельная модель-копия (ContextStateNode.maskedCopy,
// Exposition.maskedBusyCopy), синхронизация «оригинал → копии».
// ContextStateNode — первый частный случай: статус пользователя (усталость,
// настроение, сон, фаза жизни). Оригинал линкуется в User.children
// владельца; в `sharedDomainIds` перечислены домены, куда он расшарен, -
// там лежат копии без title/description, и группа видит состояние.
// ---------------------------------------------------------------------------

// ignore: must_be_immutable
abstract class ContextStateNode extends Model {
  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]); наследники
  /// статуса берут этот перечень в фабрику.
  static const jsonListPaths = ['sharedDomainIds'];

  static const fallbackHint = StateVisualHint(
    argb: 0xFF8E8E93,
    pattern: StateVisualPattern.solid,
  );

  ContextStateNode({
    super.id,
    super.title,
    super.description,
    String? ownerId,
    TimeRange? validRange,
    double? intensity,
    StateVisualHint? visualHint,
    bool isPredicted = false,
    String sourceId = '',
    List<String>? sharedDomainIds,
  })  : ownerId = ownerId ?? '',
        validRange = validRange,
        intensity = (intensity ?? 0.5).clamp(0.0, 1.0).toDouble(),
        _visualHintOverride = visualHint,
        isPredicted = isPredicted,
        sourceId = sourceId,
        sharedDomainIds = sharedDomainIds ?? <String>[];

  /// Разбирает сериализованное состояние. `super.json` форвардит аргумент
  /// в `Model.fromJson` и остаётся доступным в инициализаторах подклассов.
  ContextStateNode.stateFromJson(super.json)
      : ownerId = json['ownerId']?.toString() ?? '',
        validRange = TimeRange.fromJson(json['validRange']),
        intensity =
            (((json['intensity'] ?? 0.5) as num?) ?? 0.5).clamp(0.0, 1.0).toDouble(),
        _visualHintOverride = StateVisualHint.fromJson(json['visualHint']),
        isPredicted = (json['isPredicted'] ?? false) as bool,
        sourceId = json['sourceId']?.toString() ?? '',
        sharedDomainIds = List<String>.from(json['sharedDomainIds'] ?? const <String>[]),
        super.fromJson();

  /// Владелец состояния (id модели User).
  String ownerId;

  /// Когда состояние действительно.
  TimeRange? validRange;

  /// Сила состояния 0.0..1.0.
  double intensity;

  /// Цвет/паттерн/иконка для отрисовки на канве. Если не задан явно,
  /// возвращается классовый [defaultHint] (конструктор не может вызвать
  /// виртуальный геттер, поэтому резолв отложен до чтения).
  StateVisualHint get visualHint => _visualHintOverride ?? defaultHint;

  /// Явно заданный hint; null - использовать [defaultHint] класса.
  StateVisualHint? _visualHintOverride;

  set visualHint(StateVisualHint hint) => _visualHintOverride = hint;

  /// Факт (false) vs прогноз алгоритма (true). Прошедшие состояния -
  /// наблюдаемые факты; будущие - гипотезы, рисуются пунктиром с пониженной
  /// прозрачностью и раскрытием обоснования по тапу.
  bool isPredicted;

  /// Подсказка по умолчанию конкретного класса состояний; используется,
  /// когда при разборе не задана.
  StateVisualHint get defaultHint => fallbackHint;

  /// Домены, в которые состояние расшарено (экспонирование). Оригинал всегда
  /// лежит в приватном кластере владельца; в каждый домен из этого списка
  /// кладется маскированная копия ([maskedCopy]).
  List<String> sharedDomainIds;

  /// id оригинала у маскированной копии; '' у оригинала.
  String sourceId;

  /// Это маскированная копия, экспонированная в домен (не оригинал).
  bool get isExpositionCopy => sourceId.isNotEmpty;

  List<String> get sharedWithDomainIds => sharedDomainIds;

  /// Разобрать JSON в экземпляр того же класса, что и эта нода (нужен для
  /// [maskedCopy]: базовый класс не знает конструкторов наследников).
  ContextStateNode fromJsonOfSameType(Map<String, dynamic> json);

  /// Маскированная копия для экспонирования в домен [domainId]: тот же класс,
  /// тот же период, интенсивность и подсказка, но без текстов (`title`,
  /// `description`) и с id [copyId]; лежит в кластере домена
  /// (parents: Domain). Какую маску применять, решает [maskedFields].
  ContextStateNode maskedCopy({required String copyId, required String domainId}) {
    final json = Map<String, dynamic>.from(toJson());
    for (final field in maskedFields) {
      json[field] = '';
    }
    json['id'] = copyId;
    json['children'] = <String, String>{};
    json['parents'] = <String, String>{domainId: 'Domain'};
    json['sourceId'] = id;
    json['sharedDomainIds'] = <String>[domainId];
    return fromJsonOfSameType(json);
  }

  /// Поля, которые копия не показывает. Маску можно уточнять по классу
  /// (переопределить в наследнике).
  List<String> get maskedFields => const ['title', 'description'];

  bool get isPersonal => sharedWithDomainIds.isEmpty;

  bool isValidAt(DateTime moment) =>
      validRange == null || validRange!.contains(moment);

  /// Видно ли состояние [viewerId]: владельцу - всегда, остальным - только
  /// если расшарено в домен из [viewerDomainIds].
  bool isVisibleFor(String viewerId, Set<String> viewerDomainIds) {
    if (ownerId == viewerId) return true;
    return sharedWithDomainIds.any(viewerDomainIds.contains);
  }

  Map<String, dynamic> contextStateToJson() => {
        'ownerId': ownerId,
        'validRange': validRange?.toJson(),
        'intensity': intensity,
        'visualHint': visualHint.toJson(),
        'isPredicted': isPredicted,
        'sourceId': sourceId,
        'sharedDomainIds': sharedDomainIds,
      };
}

/// Усталость/энергия.
class FatigueState extends ContextStateNode {
  FatigueState({
    super.id,
    super.title,
    super.description,
    super.ownerId,
    super.validRange,
    super.intensity,
    super.visualHint,
    super.isPredicted,
  });

  FatigueState.fromJson(super.json) : super.stateFromJson();

  static const _hint = StateVisualHint(
    argb: 0xFFFF7043,
    pattern: StateVisualPattern.stripes,
  );

  @override
  StateVisualHint get defaultHint => _hint;

  @override
  ContextStateNode fromJsonOfSameType(Map<String, dynamic> json) =>
      FatigueState.fromJson(json);

  @override
  // ignore: overridden_fields
  final String type = 'FatigueState';

  @override
  Map<String, dynamic> toJson() => super.toJson()..addAll(contextStateToJson());

  @override
  List<Object> get props => super.props + [ownerId, intensity, visualHint];
}

/// Настроение (в т.ч. абстрактные статусы вроде «влюблен» - через title).
class MoodState extends ContextStateNode {
  MoodState({
    super.id,
    super.title,
    super.description,
    super.ownerId,
    super.validRange,
    super.intensity,
    super.visualHint,
    super.isPredicted,
  });

  MoodState.fromJson(super.json) : super.stateFromJson();

  static const _hint = StateVisualHint(
    argb: 0xFFEC407A,
    pattern: StateVisualPattern.solid,
  );

  @override
  StateVisualHint get defaultHint => _hint;

  @override
  ContextStateNode fromJsonOfSameType(Map<String, dynamic> json) =>
      MoodState.fromJson(json);

  @override
  // ignore: overridden_fields
  final String type = 'MoodState';

  @override
  Map<String, dynamic> toJson() => super.toJson()..addAll(contextStateToJson());

  @override
  List<Object> get props => super.props + [ownerId, intensity, visualHint];
}

/// Сон: сколько спал и как качественно (влияет на базу энергии).
class SleepState extends ContextStateNode {
  SleepState({
    super.id,
    super.title,
    super.description,
    super.ownerId,
    super.validRange,
    super.intensity,
    super.visualHint,
    super.isPredicted,
    this.minutesAsleep = 0,
    this.quality = 0.5,
  });

  SleepState.fromJson(super.json)
      : minutesAsleep = ((json['minutesAsleep'] ?? 0) as num?)?.toInt() ?? 0,
        quality = ((json['quality'] ?? 0.5) as num?)?.toDouble() ?? 0.5,
        super.stateFromJson();

  static const _hint = StateVisualHint(
    argb: 0xFF5C6BC0,
    pattern: StateVisualPattern.hatch,
  );

  @override
  StateVisualHint get defaultHint => _hint;

  @override
  ContextStateNode fromJsonOfSameType(Map<String, dynamic> json) =>
      SleepState.fromJson(json);

  @override
  // ignore: overridden_fields
  final String type = 'SleepState';

  final int minutesAsleep;

  /// 0.0 - совсем плохо, 1.0 - отлично выспался.
  final double quality;

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll(contextStateToJson())
    ..addAll({'minutesAsleep': minutesAsleep, 'quality': quality});

  @override
  List<Object> get props =>
      super.props + [ownerId, intensity, visualHint, minutesAsleep, quality];
}

/// Голод/сытость: движок смотрит, сколько прошло с последнего приёма пищи.
class HungerState extends ContextStateNode {
  HungerState({
    super.id,
    super.title,
    super.description,
    super.ownerId,
    super.validRange,
    super.intensity,
    super.visualHint,
    super.isPredicted,
    this.lastMealAt,
  });

  HungerState.fromJson(super.json)
      : lastMealAt = DateTime.tryParse(json['lastMealAt']?.toString() ?? ''),
        super.stateFromJson();

  static const _hint = StateVisualHint(
    argb: 0xFFFFB300,
    pattern: StateVisualPattern.dots,
  );

  @override
  StateVisualHint get defaultHint => _hint;

  @override
  ContextStateNode fromJsonOfSameType(Map<String, dynamic> json) =>
      HungerState.fromJson(json);

  @override
  // ignore: overridden_fields
  final String type = 'HungerState';

  final DateTime? lastMealAt;

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll(contextStateToJson())
    ..addAll({'lastMealAt': lastMealAt?.toIso8601String()});

  @override
  List<Object> get props =>
      super.props + [ownerId, intensity, visualHint, lastMealAt ?? ''];
}

/// Абстрактный жизненный период («сессия», «отпуск», «проект X»).
class LifePhaseState extends ContextStateNode {
  LifePhaseState({
    super.id,
    super.title,
    super.description,
    super.ownerId,
    super.validRange,
    super.intensity,
    super.visualHint,
    super.isPredicted,
  });

  LifePhaseState.fromJson(super.json) : super.stateFromJson();

  static const _hint = StateVisualHint(
    argb: 0xFF26A69A,
    pattern: StateVisualPattern.solid,
  );

  @override
  StateVisualHint get defaultHint => _hint;

  @override
  ContextStateNode fromJsonOfSameType(Map<String, dynamic> json) =>
      LifePhaseState.fromJson(json);

  @override
  // ignore: overridden_fields
  final String type = 'LifePhaseState';

  @override
  Map<String, dynamic> toJson() => super.toJson()..addAll(contextStateToJson());

  @override
  List<Object> get props => super.props + [ownerId, intensity, visualHint];
}
