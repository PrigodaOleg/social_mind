import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/pages/splash_screen.dart';

// Таймаут/ошибка задачи старта не разлогинивают локального пользователя
// (Fold 7, сборка test7: «сплэш завис → страница логина» на медленной сети).
// Решение вынесено в чистую функцию - таблица решений без виджетов.
void main() {
  group('SplashScreen.stackAfterStart', () {
    final taskStack = [NavStackEntry('/home', {}), NavStackEntry('/tasks', {})];
    final savedStack = [NavStackEntry('/home', {}), NavStackEntry('/tasks', {})];

    test('the task result wins whenever it is non-empty', () {
      expect(
        SplashScreen.stackAfterStart(
          taskResult: taskStack,
          startFailed: false,
          hasLocalUser: true,
          savedStack: savedStack,
          homeRoute: '/home',
        ),
        same(taskStack),
      );
    });

    test('a timed-out task restores the saved stack for a local user', () {
      expect(
        SplashScreen.stackAfterStart(
          taskResult: null,
          startFailed: true,
          hasLocalUser: true,
          savedStack: savedStack,
          homeRoute: '/home',
        ),
        same(savedStack),
      );
    });

    test('a failed task with no saved stack opens the home route', () {
      final stack = SplashScreen.stackAfterStart(
        taskResult: const [],
        startFailed: true,
        hasLocalUser: true,
        savedStack: null,
        homeRoute: '/home',
      );
      expect(stack!.single.path, '/home');
      expect(stack.single.args, isEmpty);
    });

    test('a failed task sends a userless device to login (null)', () {
      expect(
        SplashScreen.stackAfterStart(
          taskResult: null,
          startFailed: true,
          hasLocalUser: false,
          savedStack: savedStack,
          homeRoute: '/home',
        ),
        isNull,
      );
    });

    test('an empty task result for a local user falls back to the saved stack',
        () {
      expect(
        SplashScreen.stackAfterStart(
          taskResult: const [],
          startFailed: false,
          hasLocalUser: true,
          savedStack: savedStack,
          homeRoute: '/home',
        ),
        same(savedStack),
      );
    });
  });
}
