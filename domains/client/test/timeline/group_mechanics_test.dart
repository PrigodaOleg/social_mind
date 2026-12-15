import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/timeline/notification_router.dart';
import 'package:kinnee/timeline/schedule_engine.dart';

void main() {
  group('slotVisibilityFor', () {
    test('событие домена зрителя - full', () {
      final event = TimelineEvent(id: 'e', title: 'Ужин', originatorId: 'u1')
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
      final event = TimelineEvent(id: 'e2', title: 'Сведение', originatorId: 'u2')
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
      final event = TimelineEvent(id: 'e3', title: 'Йога', originatorId: 'u2')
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

    test('копия экспонирования прилинкована к домену, но всегда маскируется',
        () {
      // «Занят»-копия личного дела лежит в Domain.children (родитель -
      // сам домен), однако событием домена не является: только маска.
      final range = TimeRange(
        start: DateTime(2026, 6, 1, 18),
        end: DateTime(2026, 6, 1, 19),
      );
      final labeled = TimelineEvent(
        id: 'c1',
        title: '',
        originatorId: 'u2',
        timeRange: range,
      )
        ..categoryLabel = 'На репетиции'
        ..sourceId = 'orig-1';
      labeled.parents['d1'] = 'Domain';
      final ref = SchedulableRef(labeled, ownerUserId: 'u2');
      expect(slotVisibilityFor(ref, domainId: 'd1'), SlotVisibility.categoryOnly);
      expect(busyMaskLabel(ref), 'Занят • На репетиции');

      final unlabeled = TimelineEvent(
        id: 'c2',
        title: '',
        originatorId: 'u2',
        timeRange: range,
      )..sourceId = 'orig-2';
      unlabeled.parents['d1'] = 'Domain';
      expect(
        slotVisibilityFor(SchedulableRef(unlabeled, ownerUserId: 'u2'),
            domainId: 'd1'),
        SlotVisibility.busyOnly,
      );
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


  group('GraphResolver: копии «Занят»', () {
    test('просроченную копию участника резолвер не собирает', () {
      final me = User(id: 'u1', name: 'Я');
      final domain = Domain(
        id: 'd1',
        title: 'Дом',
        originatorId: 'u1',
        participantsIds: const ['u1', 'u2'],
      );
      final profile = MemberProfile(id: 'profile', userId: 'u2', name: 'Оля')
        ..parents['d1'] = 'Domain';
      final now = DateTime.now();
      TimelineEvent busy(String id, DateTime start, DateTime expires) =>
          TimelineEvent(
            id: id,
            title: '',
            originatorId: 'u2',
            timeRange: TimeRange(
              start: start,
              end: start.add(const Duration(hours: 1)),
            ),
            participantIds: const ['u2'],
          )
            ..parents['d1'] = 'Domain'
            ..sourceId = 'original-$id'
            ..copyExpiresAt = expires;
      final expired = busy('busy-old', now, now.subtract(const Duration(days: 1)));
      final live = busy(
          'busy-live', now.add(const Duration(hours: 2)), now.add(const Duration(days: 5)));
      domain.children['profile'] = 'MemberProfile';
      domain.children[expired.id] = expired.type;
      domain.children[live.id] = live.type;
      final graph = <String, Model>{
        'u1': me,
        'd1': domain,
        'profile': profile,
        expired.id: expired,
        live.id: live,
      };
      T? get<T extends Model>(String id) => graph[id] is T ? graph[id] as T : null;

      final resolved = GraphResolver(get).resolve(
        mode: TimelineMode.domainOverview,
        focusUserId: 'u1',
        domainId: 'd1',
      );

      // Срок действия копии ставит автор: просроченную никто не показывает,
      // даже пока её не убрал ни автор, ни сборщик администратора.
      expect(resolved.schedulables.map((r) => r.model.id), [live.id]);
    });
  });
}
