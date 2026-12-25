// Спайк интеграции Patrol (шаг 38): проверяет сборку тестового бандла
// (нативная инструментация Patrol + оркестратор androidx.test) и нативные
// действия без реального приложения. Прогон: `patrol test --target
// patrol_test/smoke_test.dart` (эмулятор или устройство).
//
// Тег `spike` - не входит в `--tags smoke` CI и в прогоны фермы.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

void main() {
  patrolTest(
    'spike: patrol собирается, спаунит тест и находит виджет',
    ($) async {
      await $.pumpWidgetAndSettle(
        const MaterialApp(home: Scaffold(body: Center(child: Text('patrol')))),
      );
      expect($('patrol'), findsOneWidget);
    },
    tags: ['spike'],
  );
}
