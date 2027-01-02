import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/widgets/sync_activity_indicator.dart';

import 'testing/memory_local_storage.dart';

/// Амбиентный индикатор сетевой работы: свёрнутый - неприметная иконка
/// (delayed-появление на syncing, мгновенный показ deferred/error), по тапу
/// раскрывается облако с пояснением, скрытие на idle, строки словаря en/ru.
/// Состояние подводится напрямую (setSyncActivityForTest): реальные циклы
/// синка здесь не гоняются - их переходы покрывают unit-тесты репозитория.
void main() {
  Finder pillText(WidgetTester tester) => find.descendant(
        of: find.byType(SyncActivityIndicator),
        matching: find.byType(Text),
      );

  // Кириллические подписи в flutter_test набраны квадратным тестовым
  // шрифтом: ширина 800 + textScaleFactor 0.75 (`docs/ai/18-test-gotchas.md`).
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
      home: Align(
        alignment: Alignment.topCenter,
        child: SyncActivityIndicator(repository: repository),
      ),
    ));
  }

  /// Дозатухание fade: анимация стартует в кадре, где сработал таймер
  /// delayedShow, - без дополнительного pump кадр снялся бы с opacity 0.
  Future<void> settleFade(WidgetTester tester, {bool delayed = false}) async {
    await tester.pump();
    if (delayed) {
      await tester.pump(SyncActivityIndicator.delayedShow);
    }
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
  }

  Repository repo() => Repository(
        localStorage: MemoryLocalStorage(),
        remoteStorages: const {},
      );

  testWidgets('idle hides the indicator', (tester) async {
    await pumpIndicator(tester, repository: repo());
    expect(pillText(tester), findsNothing);
    expect(find.byIcon(Icons.sync), findsNothing);
  });

  testWidgets('syncing shows as an icon after the delayed show; tap expands the wording', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.syncing());
    await tester.pump();
    // Быстрая операция: ещё не показан.
    expect(find.byIcon(Icons.sync), findsNothing);

    await settleFade(tester, delayed: true);
    // Свёрнуто: только иконка, текста нет.
    expect(find.byIcon(Icons.sync), findsOneWidget);
    expect(pillText(tester), findsNothing);

    // Тап раскрывает облако с пояснением.
    await tester.tap(find.byIcon(Icons.sync));
    await settleFade(tester);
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
    expect(find.byIcon(Icons.sync), findsNothing);
    expect(pillText(tester), findsNothing);
  });

  testWidgets('deferrals show as an icon immediately, tap reveals and wording updates', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.deferred('offline'));
    await settleFade(tester);
    expect(find.byIcon(Icons.cloud_off), findsOneWidget);
    expect(pillText(tester), findsNothing);

    // Тап раскрывает облако.
    await tester.tap(find.byIcon(Icons.cloud_off));
    await settleFade(tester);
    expect(tester.widget<Text>(pillText(tester)).data,
        'Offline — changes are saved on this device');

    // Смена причины обновляет текст честно; раскрытое облако не сворачивается.
    r.setSyncActivityForTest(const SyncActivity.deferred('unavailable'));
    await tester.pump();
    await settleFade(tester);
    expect(tester.widget<Text>(pillText(tester)).data, 'Sync deferred');

    // Подтверждённый цикл гасит индикатор и сбрасывает сворачивание.
    r.setSyncActivityForTest(const SyncActivity.idle());
    await settleFade(tester);
    expect(pillText(tester), findsNothing);
    expect(find.byIcon(Icons.sync_problem), findsNothing);

    // Следующая активность снова свёрнута: иконка без текста.
    r.setSyncActivityForTest(const SyncActivity.deferred('offline'));
    await settleFade(tester);
    expect(find.byIcon(Icons.cloud_off), findsOneWidget);
    expect(pillText(tester), findsNothing);
  });

  testWidgets('a watchdog timeout expands to the error wording', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r);

    r.setSyncActivityForTest(const SyncActivity.error('watchdog'));
    await settleFade(tester);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(pillText(tester), findsNothing);

    await tester.tap(find.byIcon(Icons.error_outline));
    await settleFade(tester);
    expect(tester.widget<Text>(pillText(tester)).data, 'Sync error');
  });

  testWidgets('ru locale uses the shared wording', (tester) async {
    final r = repo();
    await pumpIndicator(tester, repository: r, locale: const Locale('ru'));

    r.setSyncActivityForTest(const SyncActivity.syncing());
    await settleFade(tester, delayed: true);
    await tester.tap(find.byIcon(Icons.sync));
    await settleFade(tester);
    expect(tester.widget<Text>(pillText(tester)).data, 'Синхронизация…');

    r.setSyncActivityForTest(const SyncActivity.deferred('offline'));
    await tester.pump();
    await settleFade(tester);
    expect(tester.widget<Text>(pillText(tester)).data,
        'Нет сети — изменения сохранены на устройстве');
  });
}
