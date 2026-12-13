import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lib/ui/timeline/life_timeline_screen.dart'
    show debugTabSnapPhysicsTestTarget;

void main() {
  group('Тактильный пейджер вкладок (_TabSnapPhysics)', () {
    // Порог 60px: драг больше порога коммитит соседнюю вкладку на
    // отпускании, меньше — пружина возвращает. Резинка за границей.
    Future<int> settlePage(WidgetTester tester, double dragDx) async {
      final controller = PageController(viewportFraction: 1);
      int page = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PageView(
            controller: controller,
            pageSnapping: false,
            physics: debugTabSnapPhysicsTestTarget(),
            onPageChanged: (i) => page = i,
            children: List.generate(3, (i) => Center(child: Text('p$i'))),
          ),
        ),
      );
      await tester.flingFrom(
        const Offset(200, 200),
        Offset(dragDx, 0),
        1, // почти без скорости: проверяем ПОРОГ, не флинг
      );
      await tester.pumpAndSettle();
      final result = page;
      controller.dispose();
      return result;
    }

    testWidgets('драг 80px > порога 60px коммитит соседнюю вкладку', (
      tester,
    ) async {
      expect(await settlePage(tester, -80), 1);
    });

    testWidgets('драг 30px < порога — возврат на текущую вкладку', (
      tester,
    ) async {
      expect(await settlePage(tester, -30), 0);
    });
  });
}
