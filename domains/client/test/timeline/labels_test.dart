import 'dart:async';
import 'dart:typed_data';

import 'package:closers/local_storage/local_storage.dart';
import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/ui/l10n/app_localizations.dart';
import 'package:closers/ui/timeline/life_timeline_screen.dart';
import 'package:closers/ui/timeline/timeline_painters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _EmptyLocalStorage extends LocalStorage {
  @override
  Future<void> init() async {}
  @override
  String? getUserId() => null;
  @override
  Future<void> setUserId(String id) async {}
  @override
  String? getOperational(String key) => null;
  @override
  Future<void> setOperational(String key, String value) async {}
  @override
  Uint8List? getImage(String id) => null;
  @override
  Future<void> storeImage(String id, Uint8List imageBytes) async {}
  @override
  dynamic getOpItem(String id) => null;
  @override
  Future<void> storeOpItem(String id, dynamic item) async {}
  @override
  Model? getItem({required String id}) => null;
  @override
  Future<void> storeItem(dynamic item) => super.storeItem(item);
  @override
  Future<void> deleteItem(String id) => super.deleteItem(id);
}

class FakeRepository extends Repository {
  FakeRepository(User meUser)
      : super(localStorage: _EmptyLocalStorage(), remoteStorages: const {}) {
    me = meUser;
  }
}

/// Часовой пейнтер личной канвы (boundary-метки) и осевой пейнтер
/// (метки пилюль) текущего дня.
(HoursPainter?, LifeAxisPainter?) _painters(WidgetTester tester) {
  HoursPainter? hours;
  LifeAxisPainter? axis;
  for (final p in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    if (p.painter is HoursPainter) hours = p.painter as HoursPainter;
    if (p.painter is LifeAxisPainter) axis = p.painter as LifeAxisPainter;
  }
  return (hours, axis);
}

void main() {
  testWidgets('метки Сжатого: конец дня «00:00» виден у низа контента',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final repo = FakeRepository(User(id: 'me', name: 'Дима'));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SafeArea(child: LifeTimelineView(repository: repo)),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    final (hours, _) = _painters(tester);
    expect(hours, isNotNull);
    expect(hours!.boundaryLabels, isNotEmpty,
        reason: 'в Сжатом есть boundary-метки');
    final limit = hours.paintLimit;
    expect(limit, isNotNull);

    // Прежде осевые boundary-метки рисовались по СЕТКЕ маппера: позиция
    // конца суток была ниже контентного низа, paintLimit её обрезал —
    // день «заканчивался в 21:30 вместо 00:00» (device-фидбек). Теперь
    // финальная «00:00» клампится к низу контента и видна.
    final endLabels = hours.boundaryLabels
        .where((l) => l.text == '00:00')
        .toList()
      ..sort((a, b) => a.y.compareTo(b.y));
    expect(endLabels.last.y, closeTo(limit!, 1.0),
        reason: 'метка конца дня сидит на нижней границе контента, '
            'а не за paintLimit');
  });

  testWidgets('метки Сжатого: осевые и пилюльные метки не дублируют текст',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final repo = FakeRepository(User(id: 'me', name: 'Дима'));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SafeArea(child: LifeTimelineView(repository: repo)),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    final (hours, axis) = _painters(tester);
    expect(hours, isNotNull);
    expect(axis, isNotNull);

    // Прежде осевые boundary-метки считались по сетке маппера, а пилюли
    // рисованы в УПАКОВАННЫХ позициях: дедуп расходился, и осевая «19:00»
    // рисовалась на сеточном месте ниже пилюли репетиции, которая
    // заканчивается в 21:30 (device-фидбек «после репетиции метка 19:00»).
    // Теперь осевые метки берут упакованные позиции: текст момента
    // времени показывается ровно в одном месте.
    final pillTexts =
        (axis!.timeLabels ?? const []).map((l) => l.text).toSet();
    for (final label in hours!.boundaryLabels) {
      expect(pillTexts.contains(label.text), isFalse,
          reason: 'текст «${label.text}» показан и осью (@${label.y}), '
              'и меткой пилюли — момент времени задвоен');
    }
  });
}
