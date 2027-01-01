/// План окна записи синка (шаг 56 «Стабилизация слоя синка», вердикт 5.4
/// по #215, раздел «Структура repository.dart»). Чистая таблица решений
/// цикла синка: из очереди исходящих и трёх предикатов план выводит вид
/// исхода и пачки - без Repository и транспортов. По образцу
/// storage_schema.dart (отдельная библиотека, тестируется напрямую).
///
/// Таблица решений (приоритет сверху вниз):
///   1. heldByHome непуст:
///      1а. маршрутируемых (не «дом», не guard) нет -> holdHome (шаг 40)
///      1б. иначе                                  -> partialHome (изоляция,
///         шаг 57 follow-up Q4: маршрутируемые уходят, «дом» остаётся)
///   2. blockedByRef непуст          -> holdReference (шаг 57, guard)
///   3. lockedPending, sendable пуст -> holdLocked  (S1, тихий пропуск)
///   4. lockedPending                -> partial     (изоляция частичной
///     отправки, шаг 57: отправляемые уходят, залоченные остаются)
///   5. иначе                        -> full        (полное окно)
///
/// Изоляция home-unavailable (#206): раньше holdHome удерживал ВСЁ окно
/// записи, включая модели других маршрутов (легаси с пустым storageKey,
/// маршрутом «первое подключённое») - правки, не связанные с «домом»,
/// застревали вместе с ним. Теперь они уходят частичным окном, модели
/// «дома» остаются в очереди; баннер home-unavailable живёт по-прежнему
/// (код выставляется по состоянию сессии, не планом). При одном
/// неподключенном «доме» и пустом прочем трафике поведение прежнее -
/// holdHome.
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

  /// Частичное окно с неподключенным «домом» (шаг 57 follow-up Q4, PR-2):
  /// маршрутизируемые модели уходят, модели «дома» остаются в очереди.
  partialHome,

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

  /// Частичное окно (изоляция шага 57: замок или home-unavailable):
  /// окно истории закрывается только для отправленной пачки
  /// ([confirmHistoryQueueHead]) - база ребейза удержанных остаётся свежей.
  bool get isPartialWindow =>
      kind == SyncWindowKind.partial || kind == SyncWindowKind.partialHome;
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
  final unlocked = <Model>[];
  final heldLockedIds = <String>{};
  for (final item in outgoing) {
    if (isLocked(item)) {
      heldLockedIds.add(item.id);
    } else {
      unlocked.add(item);
    }
  }
  // Неподключенный «дом» (шаг 40): раньше окно записи удерживалось ЦЕЛИКОМ.
  // Изоляция (шаг 57 follow-up Q4): маршрутируемые модели уходят частичным
  // окном (partialHome), модели «дома» остаются в очереди - правки чужих
  // маршрутов (легаси «первое подключённое», другие хранилища) больше не
  // застревают вместе с «домом». Полное удержание - только когда маршрутируемых
  // отправляемых нет вовсе.
  final heldByHome = <Model>[];
  final routedSendable = <Model>[];
  for (final item in unlocked) {
    (isRoutable(item) ? routedSendable : heldByHome).add(item);
  }
  // Guard кросс-ссылок - только среди реально отправляемых: модели «дома»
  // удержаны независимо.
  final blockedByRef = <Model>[
    for (final item in routedSendable)
      if (isBlockedByRef(item, heldLockedIds)) item,
  ];
  final sendable = <Model>[
    for (final item in routedSendable)
      if (!blockedByRef.any((b) => identical(b, item))) item,
  ];
  final lockedPending = heldLockedIds.isNotEmpty;
  final SyncWindowKind kind;
  if (heldByHome.isNotEmpty && sendable.isEmpty) {
    // Ничего маршрутизируемого нет: полное удержание с баннером
    // home-unavailable (шаг 40) - прежнее поведение.
    kind = SyncWindowKind.holdHome;
  } else if (heldByHome.isNotEmpty) {
    // Изоляция home-unavailable: маршрутируемые уходят, «дом» остаётся.
    kind = SyncWindowKind.partialHome;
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
    // hold целиком решает цикл (holdReference/holdHome/holdLocked) - sendable
    // не урезается guard'ом (прежняя семантика, тест «holdReference»);
    // частичные окна отправляют только отфильтрованный список.
    sendable: kind == SyncWindowKind.holdReference ? routedSendable : sendable,
    heldLockedIds: heldLockedIds,
    heldByHome: heldByHome,
    blockedByRef: blockedByRef,
  );
}
