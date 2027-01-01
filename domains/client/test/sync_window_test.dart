// Таблица решений окна записи (шаг 56, вердикт 5.4 #215 «Структура
// repository.dart»): чистый planSyncWindow тестируется без Repository и
// транспортов. Приоритеты исходов: holdHome > holdReference > holdLocked >
// partial > full; совпадение с прежней цепочкой if / else if при guard'е,
// срабатывающем только под замком, доказуемо (см. шапку sync_window.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository/sync_window.dart';

void main() {
  List<Model> models(List<String> ids) => [
        for (final id in ids) User(id: id, name: id),
      ];

  SyncWindowPlan planFor(
    List<String> ids, {
    Set<String> locked = const {},
    Set<String> unroutable = const {},
    Set<String> blocked = const {},
  }) {
    return planSyncWindow(
      models(ids),
      isLocked: (m) => locked.contains(m.id),
      isRoutable: (m) => !unroutable.contains(m.id),
      isBlockedByRef: (m, _) => blocked.contains(m.id),
    );
  }

  test('пустая очередь - полный no-op без hold-веток', () {
    final plan = planFor(const []);
    expect(plan.kind, SyncWindowKind.full);
    expect(plan.sendable, isEmpty);
    expect(plan.heldLockedIds, isEmpty);
    expect(plan.heldByHome, isEmpty);
    expect(plan.blockedByRef, isEmpty);
    expect(plan.lockedPending, isFalse);
  });

  test('всё маршрутизируемо и без замка - полное окно', () {
    final plan = planFor(['a', 'b']);
    expect(plan.kind, SyncWindowKind.full);
    expect(plan.sendable.map((m) => m.id), ['a', 'b']);
    expect(plan.lockedPending, isFalse);
  });

  test('только залоченные - holdLocked (S1, sendable = пусто)', () {
    final plan = planFor(['l1', 'l2'], locked: {'l1', 'l2'});
    expect(plan.kind, SyncWindowKind.holdLocked);
    expect(plan.heldLockedIds, {'l1', 'l2'});
    expect(plan.sendable, isEmpty);
    expect(plan.lockedPending, isTrue);
  });

  test('замок с непустым sendable без кросс-ссылок - частичное окно', () {
    final plan = planFor(['a', 'l1'], locked: {'l1'});
    expect(plan.kind, SyncWindowKind.partial);
    expect(plan.sendable.map((m) => m.id), ['a']);
    expect(plan.heldLockedIds, {'l1'});
  });

  test('кросс-ссылка на непросинканный домен - holdReference', () {
    final plan = planFor(['a', 'l1'], locked: {'l1'}, blocked: {'a'});
    expect(plan.kind, SyncWindowKind.holdReference);
    expect(plan.blockedByRef.map((m) => m.id), ['a']);
    expect(plan.sendable.map((m) => m.id), ['a'],
        reason: 'sendable не урезается - hold целиком решает цикл');
    expect(plan.heldByHome, isEmpty);
  });

  test('неподключенный «дом» - holdHome сильнее всего (шаг 40)', () {
    final plan = planFor(['a', 'l1'],
        locked: {'l1'}, unroutable: {'a'}, blocked: {'a'});
    expect(plan.kind, SyncWindowKind.holdHome);
    expect(plan.heldByHome.map((m) => m.id), ['a']);
  });

  // Изоляция home-unavailable (шаг 57 follow-up Q4, #206): маршрутируемые
  // модели уходят частичным окном, модели «дома» остаются в очереди.
  test('неподключенный «дом» с маршрутируемыми - частичное окно (partialHome)', () {
    final plan = planFor(['home1', 'routed1', 'routed2'], unroutable: {'home1'});
    expect(plan.kind, SyncWindowKind.partialHome);
    expect(plan.sendable.map((m) => m.id), ['routed1', 'routed2']);
    expect(plan.heldByHome.map((m) => m.id), ['home1']);
    expect(plan.isPartialWindow, isTrue);
  });

  test('только «дом» в очереди - прежнее полное удержание (holdHome)', () {
    final plan = planFor(['home1'], unroutable: {'home1'});
    expect(plan.kind, SyncWindowKind.holdHome);
    expect(plan.sendable, isEmpty);
    expect(plan.isPartialWindow, isFalse);
  });

  test('«дом» + замок + маршрутируемые - partialHome, залоченные остаются', () {
    final plan = planFor(
      ['home1', 'routed1', 'l1'],
      unroutable: {'home1'},
      locked: {'l1'},
    );
    expect(plan.kind, SyncWindowKind.partialHome);
    expect(plan.sendable.map((m) => m.id), ['routed1']);
    expect(plan.heldByHome.map((m) => m.id), ['home1']);
    expect(plan.heldLockedIds, {'l1'});
  });

  test('«дом» + все маршрутируемые за guard\'ом - holdHome (отправлять нечего)', () {
    final plan = planFor(
      ['home1', 'b1'],
      unroutable: {'home1'},
      blocked: {'b1'},
    );
    expect(plan.kind, SyncWindowKind.holdHome);
    expect(plan.sendable, isEmpty);
  });

  test('holdReference без замка в очереди (маршрут домена залочен, R8)', () {
    // Ужесточение ревью 5.4 #215 п. 2(г): guard проверяет маршрут домена
    // независимо от очереди - после перезапуска под замком несинкнутый
    // домен в очереди отсутствует. blockedByRef непуст при пустых
    // heldLockedIds - исход holdReference.
    final plan = planFor(['a'], blocked: {'a'});
    expect(plan.kind, SyncWindowKind.holdReference);
    expect(plan.heldLockedIds, isEmpty);
    expect(plan.lockedPending, isFalse);
  });

  test('залоченные не попадают в heldByHome и blockedByRef', () {
    // heldByHome и blockedByRef считаются по sendable (как прежняя цепочка):
    // залоченная модель не «удержана домом» и не «заблокирована ссылкой» -
    // её исход решает holdLocked/partial. Здесь sendable непуст - окно
    // частичное, залоченный сосед удержан.
    final plan = planFor(['a', 'l'],
        locked: {'l'}, unroutable: {'l'}, blocked: {'l'});
    expect(plan.kind, SyncWindowKind.partial);
    expect(plan.sendable.map((m) => m.id), ['a']);
    expect(plan.heldByHome, isEmpty);
    expect(plan.blockedByRef, isEmpty);
    expect(plan.heldLockedIds, {'l'});
  });

  test('holdLocked сильнее partial: замок без отправляемых и без ссылок', () {
    final plan = planFor(['l1'], locked: {'l1'});
    expect(plan.kind, SyncWindowKind.holdLocked);
    // И не путается с holdReference при пустом blockedByRef.
    expect(plan.blockedByRef, isEmpty);
  });
}
