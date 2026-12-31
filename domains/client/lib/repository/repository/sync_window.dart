/// План окна записи синка (шаг 56 «Стабилизация слоя синка», вердикт 5.4
/// по #215, раздел «Структура repository.dart»). Чистая таблица решений
/// цикла синка: из очереди исходящих и трёх предикатов план выводит вид
/// исхода и пачки - без Repository и транспортов. По образцу
/// storage_schema.dart (отдельная библиотека, тестируется напрямую).
///
/// Таблица решений (приоритет сверху вниз):
///   1. heldByHome непуст            -> holdHome    (шаг 40, #206)
///   2. blockedByRef непуст          -> holdReference (шаг 57, guard)
///   3. lockedPending, sendable пуст -> holdLocked  (S1, тихий пропуск)
///   4. lockedPending                -> partial     (изоляция частичной
///     отправки, шаг 57: отправляемые уходят, залоченные остаются)
///   5. иначе                        -> full        (полное окно)
///
/// Байт-в-байт: при guard'е, который срабатывает только под замком
/// (blockedByRef непуст => heldLockedIds непуст; sendable пуст =>
/// blockedByRef пуст), таблица даёт те же исходы, что прежняя цепочка
/// if / else if в _doDelayedSync. Вид holdReference без lockedPending
/// достижим только ужесточённым guard'ом (ревью 5.4 #215, п. 2(г) -
/// маршрут домена проверяется независимо от очереди).
library;

import '../models/models.dart';

/// Вид исхода окна записи.
enum SyncWindowKind {
  /// Полное окно: вся очередь отправляется одной пачкой (partial: false).
  full,

  /// Частичное окно (шаг 57): sendable уходит, heldLockedIds остаются.
  partial,

  /// Удержание целиком: неподключенный «дом» (шаг 40, #206).
  holdHome,

  /// Удержание целиком: guard кросс-ссылок на непросинканный домен
  /// залоченного хранилища (шаг 57, п. 3.3(1)).
  holdReference,

  /// Удержание целиком: в очереди только залоченные кластеры (sendable
  /// пуст, S1) - тихий пропуск, записей нет.
  holdLocked,
}

/// Результат планирования окна записи. Поля - только данные решения:
/// печать, активность и вызов отправки остаются в цикле синка.
class SyncWindowPlan {
  final SyncWindowKind kind;

  /// Снимок очереди исходящих, из которого планировали (для печатей).
  final List<Model> outgoing;

  /// Отправляемые модели (незалоченные маршруты).
  final List<Model> sendable;

  /// Id залоченных моделей очереди (замок схемы, шаг 10).
  final Set<String> heldLockedIds;

  /// Модели, чей «дом» не подключен (шаг 40).
  final List<Model> heldByHome;

  /// Модели, удержанные guard'ом кросс-ссылок (шаг 57).
  final List<Model> blockedByRef;

  const SyncWindowPlan({
    required this.kind,
    required this.outgoing,
    required this.sendable,
    required this.heldLockedIds,
    required this.heldByHome,
    required this.blockedByRef,
  });

  /// В очереди есть залоченные модели (замок схемы).
  bool get lockedPending => heldLockedIds.isNotEmpty;
}

/// Чистый планировщик окна записи: одна функция вместо цепочки
/// if / else if с повторами `lockedPending && ...` - ровно та форма, в
/// которой ревизия 29df069 глотала частичные окна (ревью #199).
SyncWindowPlan planSyncWindow(
  List<Model> outgoing, {
  required bool Function(Model model) isLocked,
  required bool Function(Model model) isRoutable,
  required bool Function(Model model, Set<String> heldLockedIds)
      isBlockedByRef,
}) {
  // Один проход: отправляемые и залоченные id (для guard'а кросс-ссылок).
  final sendable = <Model>[];
  final heldLockedIds = <String>{};
  for (final item in outgoing) {
    if (isLocked(item)) {
      heldLockedIds.add(item.id);
    } else {
      sendable.add(item);
    }
  }
  // Неподключенный «дом» (шаг 40): окно записи удерживается ЦЕЛИКОМ, как
  // при замке схемы - правка не покидает очередь, пока «дом» не подключится
  // (переброса на другое хранилище нет); баннер - home-unavailable.
  // Изоляция частичного окна на home-unavailable (#206) - отдельный шаг
  // (follow-up дизайна 57, Q4).
  final heldByHome = sendable.where((item) => !isRoutable(item)).toList();
  final blockedByRef = <Model>[
    for (final item in sendable)
      if (isBlockedByRef(item, heldLockedIds)) item,
  ];
  final lockedPending = heldLockedIds.isNotEmpty;
  final SyncWindowKind kind;
  if (heldByHome.isNotEmpty) {
    kind = SyncWindowKind.holdHome;
  } else if (blockedByRef.isNotEmpty) {
    // Guard кросс-ссылок (шаг 57, R5/R9): тихо - индикатор не крутится,
    // ретрай не нужен - изменится со снятием замка, записью карты
    // хранилищ или доездкой домена.
    kind = SyncWindowKind.holdReference;
  } else if (lockedPending && sendable.isEmpty) {
    // В очереди только залоченные кластеры (sendable = ∅, S1): записи нет
    // вообще. Пустой outgoingSnapshot (wake/удаления-циклы) сюда не
    // попадает: lockedPending false - полный no-op без «Schema lock».
    kind = SyncWindowKind.holdLocked;
  } else if (lockedPending) {
    kind = SyncWindowKind.partial;
  } else {
    kind = SyncWindowKind.full;
  }
  return SyncWindowPlan(
    kind: kind,
    outgoing: outgoing,
    sendable: sendable,
    heldLockedIds: heldLockedIds,
    heldByHome: heldByHome,
    blockedByRef: blockedByRef,
  );
}
