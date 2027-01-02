import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/user_profile.dart';
import 'package:kinnee/ui/widgets/acquaintance_qr.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'testing/memory_local_storage.dart';

// Шаг 47 (P1-19): QR знакомства в профиле. Виджет AcquaintanceQr общий с
// страницей приглашений: payload собирает InvitationService, неполный
// профиль (нет имени или ключа хранилища) - подсказка вместо QR.
void main() {
  // Квадратный тестовый шрифт (глиф = 1em): подписи профиля на ширине
  // телефона дают RenderFlex overflow, хотя на устройстве помещаются.
  // Рабочая пара - ширина 800 + textScaleFactor 0.75 (см. `docs/ai/18-test-gotchas.md`).
  const screenW = 800.0;
  const screenH = 812.0;
  const textScale = 0.75;

  Widget app(Widget home) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      );

  Future<Repository> pumpProfile(WidgetTester tester, User user) async {
    tester.view.physicalSize = const Size(screenW, screenH);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final localStorage = MemoryLocalStorage()..seed([user]);
    final repository = Repository(
      localStorage: localStorage,
      remoteStorages: {},
    );
    // Тестовый путь «после init» без таймеров синка: postponeSync тихо
    // разойдётся (_sync == null), см. Repository.postponeSync.
    repository.late = false;
    repository.myId = user.id;

    await tester.pumpWidget(app(UserProfilePage(repository)));
    await tester.pumpAndSettle();
    return repository;
  }

  // Клиентский id - UUID v4: parseAcquaintanceQr валидирует формат (#190).
  User fullUser() => User(
        id: '123e4567-e89b-42d3-a456-426614174000',
        name: 'Ольга',
        storageKey: 'FirebaseRealtimeDatabase',
      );

  testWidgets(
    'AcquaintanceQr renders a QR for the real payload of the current user',
    (tester) async {
      final repository = await pumpProfile(tester, fullUser());

      // Payload собирает тот же сервис, что и страница приглашений, и несёт
      // данные текущего пользователя.
      final payload = InvitationService(repository).acquaintanceQrPayload();
      final parsed = InvitationService.parseAcquaintanceQr(payload);
      expect(parsed, isNotNull);
      expect(parsed!.userId, '123e4567-e89b-42d3-a456-426614174000');
      expect(parsed.name, 'Ольга');
      expect(parsed.storageKey, 'FirebaseRealtimeDatabase');

      await tester.pumpWidget(app(AcquaintanceQr(payload: payload)));
      await tester.pumpAndSettle();
      expect(find.byType(PrettyQrView), findsOneWidget);
    },
  );

  testWidgets('Profile QR button opens the acquaintance QR', (tester) async {
    await pumpProfile(tester, fullUser());

    await tester.tap(find.byIcon(Icons.qr_code_2));
    await tester.pumpAndSettle();

    // Шторка показывает общий виджет с настоящим QR (не заглушку).
    expect(find.byType(AcquaintanceQr), findsOneWidget);
    expect(find.byType(PrettyQrView), findsOneWidget);
    expect(find.text('Hello, world in QR form!'), findsNothing);
  });

  testWidgets(
    'Profile QR shows the fill-name hint when the payload is incomplete',
    (tester) async {
      // Нет имени: знакомство с пустым именем даёт контакт без имени -
      // вместо QR подсказка заполнить профиль.
      await pumpProfile(
        tester,
        User(id: 'u2', name: '', storageKey: 'FirebaseRealtimeDatabase'),
      );

      await tester.tap(find.byIcon(Icons.qr_code_2));
      await tester.pumpAndSettle();

      final context = tester.element(find.byType(AcquaintanceQr));
      expect(
        find.text(AppLocalizations.of(context).acquaintanceQrFillProfile),
        findsOneWidget,
      );
      expect(find.byType(PrettyQrView), findsNothing);
    },
  );
}
