import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/deep_links.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/invitation.dart';
import 'package:kinnee/ui/pages/qr_scanner.dart';

import 'fake_local_storage.dart';

// Репозиторий на фейковом хранилище: без Isar/Firebase.
Repository _testRepository({String? userId, bool initialized = true}) {
  final repo = Repository(localStorage: FakeLocalStorage());
  repo.knownRemoteStorages.clear();
  if (initialized) repo.late = false;
  if (userId != null) repo.myId = userId;
  return repo;
}

Widget _dummyPageBuilder(Repository repository, {dynamic args}) => const SizedBox();

// Собрать параметр d так же, как InvitationService: base64url без padding.
String _encodePayload(Map<String, dynamic> json) {
  return base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
}

void main() {
  group('mapInvitationLinkToRouterUri', () {
    test('custom scheme join link maps to /invitations?d=', () {
      final mapped = mapInvitationLinkToRouterUri(Uri.parse('kinnee://join?d=abc123'));
      expect(mapped, Uri(path: '/invitations', queryParameters: {'d': 'abc123'}));
    });

    test('custom scheme is case-insensitive', () {
      final mapped = mapInvitationLinkToRouterUri(Uri.parse('KINNEE://JOIN?d=x1'));
      expect(mapped!.path, '/invitations');
      expect(mapped.queryParameters['d'], 'x1');
    });

    test('landing https url maps to /invitations?d=', () {
      final mapped = mapInvitationLinkToRouterUri(Uri.parse('$acquaintanceLinkBaseUrl?d=abc'));
      expect(mapped!.path, '/invitations');
      expect(mapped.queryParameters['d'], 'abc');
    });

    test('future app links https host/join maps the same way', () {
      final mapped = mapInvitationLinkToRouterUri(Uri.parse('https://closee.app/join?d=abc'));
      expect(mapped!.path, '/invitations');
      expect(mapped.queryParameters['d'], 'abc');
    });

    test('other links pass through unchanged (null)', () {
      expect(mapInvitationLinkToRouterUri(Uri.parse('https://example.com/')), isNull);
      expect(mapInvitationLinkToRouterUri(Uri.parse('https://prigodaoleg.github.io/social_mind/other?d=abc')), isNull);
      expect(mapInvitationLinkToRouterUri(Uri.parse('kinnee://evil?d=abc')), isNull);
      expect(mapInvitationLinkToRouterUri(Uri.parse('kinnee://join')), isNull);
      expect(mapInvitationLinkToRouterUri(Uri.parse('mailto:a@b.c')), isNull);
    });
  });

  group('mapMeshPairLinkToRouterUri (шаг 51 PR 4)', () {
    test('kinnee://meshPair maps to /meshPair', () {
      final mapped = mapMeshPairLinkToRouterUri(Uri.parse('kinnee://meshPair'));
      expect(mapped, Uri(path: kMeshPairRouteName));
    });

    test('payload d is passed through (case-insensitive scheme/host)', () {
      final mapped =
          mapMeshPairLinkToRouterUri(Uri.parse('KINNEE://MESHPAIR?d=%7B%22x%22%3A1%7D'));
      expect(mapped!.path, kMeshPairRouteName);
      expect(mapped.queryParameters['d'], '{"x":1}');
    });

    test('other hosts and schemes are not mesh links (null)', () {
      expect(mapMeshPairLinkToRouterUri(Uri.parse('kinnee://join')), isNull);
      expect(mapMeshPairLinkToRouterUri(Uri.parse('kinnee://meshpair2')), isNull);
      expect(mapMeshPairLinkToRouterUri(Uri.parse('https://meshPair')), isNull);
    });

    test('combined mapper: mesh first, invitations second', () {
      expect(
        mapDeepLinkToRouterUri(Uri.parse('kinnee://meshPair'))!.path,
        kMeshPairRouteName,
      );
      expect(
        mapDeepLinkToRouterUri(Uri.parse('kinnee://join?d=abc'))!.path,
        '/invitations',
      );
      expect(mapDeepLinkToRouterUri(Uri.parse('https://example.com/')), isNull);
    });
  });

  group('meshPair link via setNewRoutePath', () {
    late AppRouterDelegate delegate;

    setUp(() {
      delegate = AppRouterDelegate(
        initialRoute: (path: '/splash', constructor: _dummyPageBuilder, args: {}),
        unknownRoute: (path: '/unknown', constructor: _dummyPageBuilder, args: {}),
        routes: {
          '/login': _dummyPageBuilder,
          // Ровно как в app.dart: зарегистрированный маршрут /meshPair -
          // свёртка «последний сегмент = id» к нему не применяется.
          kMeshPairRouteName: _dummyPageBuilder,
        },
      );
    });

    test('logged in: /meshPair lands on the stack with the payload arg', () async {
      delegate.repository = _testRepository(userId: 'u1');

      await delegate.setNewRoutePath(
          mapMeshPairLinkToRouterUri(Uri.parse('kinnee://meshPair?d=offer1'))!);

      expect(delegate.navStack.last.path, kMeshPairRouteName);
      expect(delegate.navStack.last.args['d'], 'offer1');
    });

    test('logged out: login first, deferred /meshPair applied after login', () async {
      delegate.repository = _testRepository();

      await delegate
          .setNewRoutePath(mapMeshPairLinkToRouterUri(Uri.parse('kinnee://meshPair'))!);

      expect(delegate.navStack.single.path, '/login');

      delegate.repository.myId = 'u1';
      await delegate.pushReplacementNamed('/login');

      expect(delegate.navStack.single.path, kMeshPairRouteName);
      expect(delegate.navStack.single.args.containsKey('d'), isFalse,
          reason: 'без payload аргумента d нет');
    });
  });

  group('join links via setNewRoutePath', () {
    late AppRouterDelegate delegate;

    setUp(() {
      delegate = AppRouterDelegate(
        initialRoute: (path: '/splash', constructor: _dummyPageBuilder, args: {}),
        unknownRoute: (path: '/unknown', constructor: _dummyPageBuilder, args: {}),
        routes: {
          '/login': _dummyPageBuilder,
          '/invitations': _dummyPageBuilder,
        },
      );
    });

    test('logged in: target lands on top of the history head (D8)', () async {
      delegate.repository = _testRepository(userId: 'u1');

      // Как в DeepLinkHandler: ссылка преобразуется до setNewRoutePath.
      await delegate.setNewRoutePath(mapInvitationLinkToRouterUri(Uri.parse('kinnee://join?d=abc123'))!);

      expect(delegate.navStack.last.path, '/invitations');
      expect(delegate.navStack.last.args['d'], 'abc123');
      // «Назад» вернёт на страницу, что была в голове истории.
      expect(delegate.canGoBack, isTrue);
    });

    test('logged out: login first, deferred target applied after login', () async {
      delegate.repository = _testRepository();

      // Как в DeepLinkHandler: ссылка преобразуется до setNewRoutePath.
      await delegate.setNewRoutePath(mapInvitationLinkToRouterUri(Uri.parse('kinnee://join?d=abc123'))!);

      expect(delegate.navStack.single.path, '/login');

      delegate.repository.myId = 'u1';
      await delegate.pushReplacementNamed('/login');

      expect(delegate.navStack.single.path, '/invitations');
      expect(delegate.navStack.single.args['d'], 'abc123');
    });

    test('cold start defers the link; restore puts it on top of the stack', () async {
      final repo = _testRepository(initialized: false);
      delegate.repository = repo;

      // Как в DeepLinkHandler: ссылка преобразуется до setNewRoutePath.
      await delegate.setNewRoutePath(mapInvitationLinkToRouterUri(Uri.parse('kinnee://join?d=abc123'))!);

      expect(delegate.navStack.single.path, '/splash');

      repo.myId = 'u1';
      repo.late = false;
      delegate.replaceNavigationStack([NavStackEntry('/login', {})]);

      expect(delegate.navStack.map((e) => e.path), ['/login', '/invitations']);
      expect(delegate.navStack.last.args['d'], 'abc123');
    });
  });

  group('invitation page deep link payload', () {
    testWidgets('acquaintance d shows confirm dialog; confirm sends invitation', (tester) async {
      final storage = FakeLocalStorage();
      final repo = Repository(localStorage: storage);
      repo.knownRemoteStorages.clear();

      final me = User(id: 'me', name: 'me');
      storage.storedModels['me'] = me;
      repo.myId = 'me';

      final d = _encodePayload({
        'type': 'acquaintance',
        // Клиентский UUID v4: parseAcquaintanceQr валидирует формат (#190)
        'userId': '123e4567-e89b-42d3-a456-426614174000',
        'name': 'Alice',
        'storageKey': '',
        'storageInstance': '',
      });
      final url = '$acquaintanceLinkBaseUrl?d=$d';

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InvitationPage(repo, d: url),
      ));
      // Постфрейм-обработка d + анимация диалога.
      await tester.pump();
      await tester.pump();

      expect(find.text('Add acquaintance?'), findsOneWidget);
      expect(find.text('Send an acquaintance invitation to Alice?'), findsOneWidget);

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      // Приглашение создано локально: адресат - инициатор из QR.
      final invitations = storage.storedModels.values.whereType<Invitation>().toList();
      expect(invitations, isNotEmpty);
      expect(invitations.first.inviteeId, '123e4567-e89b-42d3-a456-426614174000');
      expect(invitations.first.invitationType, InvitationType.acquaintance);
    });

    testWidgets('bare payload d (deeplink route form) shows confirm dialog', (tester) async {
      final storage = FakeLocalStorage();
      final repo = Repository(localStorage: storage);
      repo.knownRemoteStorages.clear();

      final me = User(id: 'me', name: 'me');
      storage.storedModels['me'] = me;
      repo.myId = 'me';

      // Ровно эту форму доставляет диплинк kinnee://join?d=<payload>:
      // mapInvitationLinkToRouterUri ведет на /invitations?d=<payload>,
      // и страница получает сам payload без URL-обертки. До фикса здесь
      // был snackbar «QR code is not recognized» (ферма A1).
      final d = _encodePayload({
        'type': 'acquaintance',
        // Клиентский UUID v4: parseAcquaintanceQr валидирует формат (#190)
        'userId': '123e4567-e89b-42d3-a456-426614174000',
        'name': 'Alice',
        'storageKey': '',
        'storageInstance': '',
      });

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InvitationPage(repo, d: d),
      ));
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('Add acquaintance?'), findsOneWidget);
      expect(find.text('Send an acquaintance invitation to Alice?'), findsOneWidget);
      // Snackbar ошибки не показан
      expect(find.text('QR code is not recognized'), findsNothing);
    });

    testWidgets('domain join d: QR-ветка удалена (шаг 30) - «не распознано»', (tester) async {
      final storage = FakeLocalStorage();
      final repo = Repository(localStorage: storage);
      repo.knownRemoteStorages.clear();

      final me = User(id: 'me', name: 'me');
      storage.storedModels['me'] = me;
      repo.myId = 'me';

      final d = _encodePayload({
        'type': 'domainJoin',
        'invitationId': 'inv1',
        'storageKey': 'rs',
        'storageInstance': 'https://example.org',
      });

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InvitationPage(repo, d: 'kinnee://join?d=$d'),
      ));
      await tester.pump();
      await tester.pump();

      // Диалога domainJoin больше нет: приглашение в домен живёт по инбоксу
      // и индексу (D10 дизайн-дока шага 30), не по QR-ссылке.
      expect(find.text('Join a shared domain?'), findsNothing);
      expect(find.text('QR code is not recognized'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('unrecognized d shows snackbar', (tester) async {
      final storage = FakeLocalStorage();
      final repo = Repository(localStorage: storage);
      repo.knownRemoteStorages.clear();

      final me = User(id: 'me', name: 'me');
      storage.storedModels['me'] = me;
      repo.myId = 'me';

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InvitationPage(repo, d: 'https://example.com/unrelated?d=zzz'),
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('QR code is not recognized'), findsOneWidget);
      // Прогнать таймеры SnackBar (автозакрытие), чтобы тест не оставил их висеть.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });

  group('QrScannerPage', () {
    testWidgets('renders title and hint without a camera', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: QrScannerPage(),
      ));
      await tester.pump();

      expect(find.text('Scan QR code'), findsOneWidget);
      expect(find.text('Point the camera at the QR code'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
