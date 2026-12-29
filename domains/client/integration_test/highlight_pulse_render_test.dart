// Пульс-подсветка тайла задачи на РЕАЛЬНОМ рендерере устройства: рамка
// рисуется и меняет фазу (проверка кандидата «Impeller не рисует ореол» из
// user-scenario #190, F2). Бэкенд не нужен: In-memory хранилище, страница
// списка открывается напрямую с highlightTaskId.
//
// Запуск: iOS-симулятор — `flutter drive --driver=test_driver/integration_test.dart
// --target=integration_test/highlight_pulse_render_test.dart -d <udid>`
// (рецепт tool/run_auth_e2e_tests.sh: `flutter test -d` на iOS host-харнессе
// отвечает «No tests were found»); Android — `flutter test <этот файл> -d <serial>`.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/task_list.dart';

import '../test/testing/memory_local_storage.dart';

const _rootKey = ValueKey('highlight_render_root');

/// Цвет пикселя кадра в логических координатах (через RepaintBoundary —
/// то, что реально растеризовал движок на этом устройстве).
Future<List<int>> _pixelAt(WidgetTester tester, Offset global) async {
  final boundary =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(_rootKey));
  final image = await boundary.toImage(pixelRatio: 1);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final x = global.dx.floor().clamp(0, image.width - 1);
  final y = global.dy.floor().clamp(0, image.height - 1);
  final i = (y * image.width + x) * 4;
  final data = bytes!;
  final pixel = [
    data.getUint8(i),
    data.getUint8(i + 1),
    data.getUint8(i + 2),
    data.getUint8(i + 3),
  ];
  image.dispose();
  return pixel;
}

int _distance(List<int> a, List<int> b) =>
    (a[0] - b[0]).abs() + (a[1] - b[1]).abs() + (a[2] - b[2]).abs();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('рамка пульса рисуется на устройстве и анимируется', (tester) async {
    final me = User(id: 'me', name: 'Я');
    final store = MemoryLocalStorage();
    final list = TaskList(id: 'list-1', title: 'Дела')..parents['me'] = 'User';
    final task = Task(id: 'task-1', title: 'Проверка подсветки', originatorId: 'me');
    list.addTask(task);
    store.seed([me, list, task]);
    final repo = Repository(localStorage: store, remoteStorages: {});
    repo.me = me;
    await repo.init();

    await tester.pumpWidget(RepaintBoundary(
      key: _rootKey,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: TaskListPage(repo, id: 'list-1', highlightTaskId: 'task-1'),
      ),
    ));

    // Ждём начала пульса (тайл на месте, приложение на переднем плане).
    var appeared = false;
    for (var i = 0; i < 40 && !appeared; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      appeared = find.byKey(UiKeys.taskTileHighlight).evaluate().isNotEmpty;
    }
    expect(appeared, isTrue, reason: 'подсветка не началась за 4 с');

    final rect = tester.getRect(find.byKey(UiKeys.taskTileHighlight));
    expect(rect.height, greaterThan(20), reason: 'рамка обхватывает тайл');
    // Середина верхней грани: полоса рамки 2..3,5 px; фон тайла — глубже.
    final edge = rect.topCenter + const Offset(0, 1);
    final inside = rect.topCenter + const Offset(0, 14);
    final background = await _pixelAt(tester, inside);

    // Полтора периода: фаза должна пройти и минимум, и максимум.
    final samples = <List<int>>[];
    for (var i = 0; i < 7; i++) {
      samples.add(await _pixelAt(tester, edge));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final sums = samples.map((p) => p[0] + p[1] + p[2]).toList();
    final spread = sums.reduce((a, b) => a > b ? a : b) -
        sums.reduce((a, b) => a < b ? a : b);
    final maxContrast =
        samples.map((p) => _distance(p, background)).reduce((a, b) => a > b ? a : b);

    expect(maxContrast, greaterThan(20),
        reason: 'рамка отличается от фона тайла: пиксели $samples, фон $background');
    expect(spread, greaterThan(30),
        reason: 'рамка анимируется (альфа 0,35 → 1,0): яркость граней $sums');
  });
}
