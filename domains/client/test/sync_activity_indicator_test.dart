import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/widgets/sync_activity_indicator.dart';

import 'testing/memory_local_storage.dart';

/// Амбиентный индикатор сетевой работы: delayed-появление на syncing,
/// мгновенный показ deferred/error, скрытие на idle, строки словаря en/ru.
/// Состояние подводится напрямую (setSyncActivityForTest): реальные циклы
/// синка здесь не гоняются - их переходы покрывают unit-тесты репозитория.
void main() {
  Finder pillText(WidgetTester tester) => find.descendant(
        of: find.byType(SyncActivityIndicator),
        matching: find.byType(Text),
      );

  // Кириллические подписи в flutter_test набраны квадратным тестовым
  // шрифтом: ширина 800 + textScaleFactor 0.75 (AGENTS.md, раздел 3).
  Future<void> pumpIndicator(
    WidgetTester tester, {
    required Repository repository,
    Locale? locale,
  }) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Align(alignment: Alignment.topCenter, child: SyncActivityIndicator(repository: repository)),
    ));
  }

  Repository repo() => Repository(
        localStorage: MemoryLocalStorage(),
        remoteStorages: const {},
      );

  testWidgets('idle hides the indicator', (tester) async {
    await pumpIndicator(tester, repository: repo());
    expect(pillText(tester), findsNothing);
  });

  testWidgets('syncing appears only after the delayed show', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.syncing());
    await tester.pump();
    // Быстрая операция: ещё не показан.
    expect(pillText(tester), findsNothing);

    await tester.pump(SyncActivityIndicator.delayedShow);
    expect(pillText(tester), findsOneWidget);
    expect(tester.widget<Text>(pillText(tester)).data, 'Syncing…');
  });

  testWidgets('a fast operation never shows the indicator', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.syncing());
    await tester.pump();
    // Успела до задержки - показ не должен начаться.
    r.setSyncActivityForTest(const SyncActivity.idle());
    await tester.pump();
    await tester.pump(SyncActivityIndicator.delayedShow);
    expect(pillText(tester), findsNothing);
  });

  testWidgets('deferrals show immediately, a confirmed cycle hides', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.deferred('offline'));
    await tester.pump();
    expect(tester.widget<Text>(pillText(tester)).data,
        'Offline — changes are saved on this device');

    // Ретрай-цикл не гасит устойчивое состояние (нет мерцания между
    // циклами), а смена причины обновляет сообщение честно.
    r.setSyncActivityForTest(const SyncActivity.syncing());
    await tester.pump();
    expect(pillText(tester), findsOneWidget);

    r.setSyncActivityForTest(const SyncActivity.deferred('unavailable'));
    await tester.pump();
    expect(tester.widget<Text>(pillText(tester)).data, 'Sync deferred');

    // Подтверждённый цикл гасит индикатор.
    r.setSyncActivityForTest(const SyncActivity.idle());
    await tester.pump();
    expect(pillText(tester), findsNothing);
  });

  testWidgets('a watchdog timeout shows the error wording', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.error('watchdog'));
    await tester.pump();
    expect(tester.widget<Text>(pillText(tester)).data, 'Sync error');
  });

  testWidgets('ru locale uses the shared wording', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r, locale: const Locale('ru'));

    r.setSyncActivityForTest(const SyncActivity.syncing());
    await tester.pump();
    await tester.pump(SyncActivityIndicator.delayedShow);
    expect(tester.widget<Text>(pillText(tester)).data, 'Синхронизация…');

    r.setSyncActivityForTest(const SyncActivity.deferred('offline'));
    await tester.pump();
    expect(tester.widget<Text>(pillText(tester)).data,
        'Нет сети — изменения сохранены на устройстве');
  });
}
