import 'package:flutter_test/flutter_test.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/notification_router.dart';
import 'package:closers/timeline/schedule_engine.dart';

void main() {
  group('groupSyncWindows', () {
    final day = DateTime(2026, 6, 1, 8);

    test('пересечение свободных остатков всех участников', () {
      final windows = groupSyncWindows(
        {
          'u1': [TimeRange(start: day, end: day.add(const Duration(hours: 2)))],
          'u2': [
            TimeRange(
              start: day.add(const Duration(hours: 1)),
              end: day.add(const Duration(hours: 3)),
            ),
          ],
        },
        window: TimeRange(start: day, end: day.add(const Duration(hours: 4))),
      );
      // u1 занят 08-10, u2 занят 09-11 -> вместе свободны только 11:00-12:00.
      expect(windows, hasLength(1));
      expect(windows.first.start, day.add(const Duration(hours: 3)));
      expect(windows.first.end, day.add(const Duration(hours: 4)));
    });

    test('сон участника съедает окно', () {
      final windows = groupSyncWindows(
        {
          'u1': [TimeRange(start: day, end: day.add(const Duration(hours: 7)))],
          'u2': const [],
        },
        window: TimeRange(start: day, end: day.add(const Duration(hours: 8))),
      );
      expect(windows.map((w) => w.start), everyElement(day.add(const Duration(hours: 7))));
    });

    test('короткие остатки (< min) отбрасываются', () {
      final windows = groupSyncWindows(
        {
          'u1': [
            TimeRange(start: day, end: day.add(const Duration(minutes: 119))),
            TimeRange(
              start: day.add(const Duration(hours: 2)),
              end: day.add(const Duration(hours: 2, minutes: 1)),
            ),
          ],
        },
        window: TimeRange(start: day, end: day.add(const Duration(hours: 3))),
        minDuration: const Duration(minutes: 30),
      );
      // Свободно только 1 мин во втором часу - не окно; в первом часу
      // 119 мин < 3ч? Свободно 09:59-10:00 (1 мин) и 10:01-11:00 (59 мин).
      expect(windows, hasLength(1));
      expect(windows.first.duration, const Duration(minutes: 59));
    });

    test('пустая карта - пустой результат', () {
      expect(
        groupSyncWindows(
          {},
          window: TimeRange(start: day, end: day.add(const Duration(hours: 1))),
        ),
        isEmpty,
      );
    });
  });

  group('slotVisibilityFor', () {
    test('событие домена зрителя - full', () {
      final event = DomainEvent(id: 'e', title: 'Ужин', originatorId: 'u1')
        ..timeRange = TimeRange(
          start: DateTime(2026, 6, 1, 18),
          end: DateTime(2026, 6, 1, 19),
        );
      event.parents['d1'] = 'Domain';
      final ref = SchedulableRef(event, ownerUserId: 'u1');
      expect(
        slotVisibilityFor(ref, domainId: 'd1'),
        SlotVisibility.full,
      );
    });

    test('чужое событие с categoryLabel - categoryOnly', () {
      final event = DomainEvent(id: 'e2', title: 'Сведение', originatorId: 'u2')
        ..timeRange = TimeRange(
          start: DateTime(2026, 6, 1, 18),
          end: DateTime(2026, 6, 1, 19),
        )
        ..categoryLabel = 'На репетиции';
      final ref = SchedulableRef(event, ownerUserId: 'u2');
      expect(
        slotVisibilityFor(ref, domainId: 'd1'),
        SlotVisibility.categoryOnly,
      );
      expect(busyMaskLabel(ref), 'Занят • На репетиции');
    });

    test('чужое без метки - busyOnly «Личное время»', () {
      final event = DomainEvent(id: 'e3', title: 'Йога', originatorId: 'u2')
        ..timeRange = TimeRange(
          start: DateTime(2026, 6, 1, 18),
          end: DateTime(2026, 6, 1, 19),
        );
      final ref = SchedulableRef(event, ownerUserId: 'u2');
      expect(
        slotVisibilityFor(ref, domainId: 'd1'),
        SlotVisibility.busyOnly,
      );
      expect(busyMaskLabel(ref), 'Занят • Личное время');
    });
  });

  group('routeNotification', () {
    test('нет политики - обычная доставка', () {
      expect(
        routeNotification(const IncomingNotification(), null),
        NotificationVerdict.deliverPush,
      );
    });

    test('urgent проходит сквозь muteAll при allowUrgentBreakthrough', () {
      expect(
        routeNotification(
          const IncomingNotification(urgent: true),
          const NotificationPolicy(mode: NotificationMode.muteAll),
        ),
        NotificationVerdict.deliverPush,
      );
    });

    test('urgent глушится при allowUrgentBreakthrough: false', () {
      expect(
        routeNotification(
          const IncomingNotification(urgent: true),
          const NotificationPolicy(
            mode: NotificationMode.muteAll,
            allowUrgentBreakthrough: false,
          ),
        ),
        NotificationVerdict.holdForDigest,
      );
    });

    test('whitelistOnly: свой домен пушинем, чужой - в digest', () {
      const policy = NotificationPolicy(
        mode: NotificationMode.whitelistOnly,
        allowedDomainIds: {'family'},
      );
      expect(
        routeNotification(
          const IncomingNotification(fromDomainId: 'family'),
          policy,
        ),
        NotificationVerdict.deliverPush,
      );
      expect(
        routeNotification(
          const IncomingNotification(fromDomainId: 'work'),
          policy,
        ),
        NotificationVerdict.holdForDigest,
      );
    });

    test('whitelistOnly по пользователю', () {
      const policy = NotificationPolicy(
        mode: NotificationMode.whitelistOnly,
        allowedUserIds: {'u42'},
      );
      expect(
        routeNotification(
          const IncomingNotification(fromUserId: 'u42'),
          policy,
        ),
        NotificationVerdict.deliverPush,
      );
    });

    test('digestOnFinish: false - тихая доставка вместо digest', () {
      expect(
        routeNotification(
          const IncomingNotification(),
          const NotificationPolicy(
            mode: NotificationMode.muteAll,
            digestOnFinish: false,
          ),
        ),
        NotificationVerdict.deliverSilently,
      );
    });

    test('политика слота перекрывает домен (effectivePolicy)', () {
      const slot = NotificationPolicy(mode: NotificationMode.muteAll);
      const domain = NotificationPolicy(mode: NotificationMode.allowAll);
      expect(effectivePolicy(slot, domain), same(slot));
      expect(effectivePolicy(null, domain), same(domain));
      expect(effectivePolicy(null, null), isNull);
    });
  });

  group('NotificationPolicy JSON', () {
    test('roundtrip', () {
      const policy = NotificationPolicy(
        mode: NotificationMode.whitelistOnly,
        allowedDomainIds: {'a', 'b'},
        allowedUserIds: {'u1'},
        allowUrgentBreakthrough: false,
        digestOnFinish: false,
      );
      final restored = NotificationPolicy.fromJson(policy.toJson())!;
      expect(restored, policy);
      expect(restored.mode, NotificationMode.whitelistOnly);
    });

    test('сломанный json - дефолт', () {
      final restored = NotificationPolicy.fromJson(null);
      expect(restored, isNull);
      final empty = NotificationPolicy.fromJson(<String, dynamic>{})!;
      expect(empty.mode, NotificationMode.allowAll);
      expect(empty.allowUrgentBreakthrough, isTrue);
    });
  });
}
