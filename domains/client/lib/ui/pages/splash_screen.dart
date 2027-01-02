import 'package:animated_splash_screen/animated_splash_screen.dart';
import 'package:page_transition/page_transition.dart';
import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';
import 'package:kinnee/repository/repository.dart';
import '../navigation.dart';

class SplashScreen extends StatelessWidget {
  static const routeName = '/splash';
  const SplashScreen(
    this.repository,
    {
      super.key,
      required this.nextRoute,
      required this.lottieAsset,
      this.homeRoute = '/home',
      this.backgroundTask
    }
  );

  final String nextRoute;
  final String lottieAsset;
  final Repository repository;
  final Future<List<NavStackEntry>?> Function(Repository repository)? backgroundTask;

  /// Маршрут «Сводки»: открывается локальному пользователю, когда задача
  /// старта не удалась и сохранённого стека нет.
  final String homeRoute;

  get splash => null;

  /// Какой стек открыть после фоновой задачи старта.
  ///
  /// Задача отработала - её стек. Задача не уложилась в таймаут или упала -
  /// локальный пользователь всё равно входит в приложение (local-first:
  /// удалённые хранилища доедут, когда сеть позволит), логин - только если
  /// локального пользователя нет. Раньше таймаут отдавал логин: на медленной
  /// сети `Repository.init()` (в нём - инициализация удалённых хранилищ) не
  /// укладывался в 30 с, и залогиненный пользователь видел «сплэш завис →
  /// страница логина» (Fold 7, сборка test7).
  static List<NavStackEntry>? stackAfterStart({
    required List<NavStackEntry>? taskResult,
    required bool startFailed,
    required bool hasLocalUser,
    required List<NavStackEntry>? savedStack,
    required String homeRoute,
  }) {
    if (taskResult != null && taskResult.isNotEmpty) return taskResult;
    if (!hasLocalUser) return null;
    final List<NavStackEntry>? saved = savedStack;
    if (saved != null && saved.isNotEmpty) return saved;
    return [NavStackEntry(homeRoute, {})];
  }

  Future<String> routeFunction(BuildContext context) async {
    // Навигатор ищем до await: после асинхронного разрыва context splash
    // использовать нельзя (анализатор: use_build_context_synchronously).
    final navigator = Navigator.of(context) as AppNavigatorState;
    // Будущее задачи - строго в типе поля. У функции, объявленной как
    // Future<List<NavStackEntry>> (без ?), проверка аргумента onTimeout
    // падала TypeError: задача «падала», и вошедший пользователь попадал на
    // логин вместо восстановленного стека.
    Future<List<NavStackEntry>?> runTask() async =>
        backgroundTask?.call(repository);
    List<NavStackEntry>? lastNavStack;
    var startFailed = false;
    try {
      // Фоновая задача старта может упасть или зависнуть на сетевых операциях,
      // но приложение обязано покинуть splash: таймаут возвращает управление,
      // дальше показывается восстановленный стек (локальный пользователь
      // есть) либо логин.
      lastNavStack = await runTask().timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          startFailed = true;
          return null;
        },
      );
    } catch (error) {
      alphaLog('splash.background.failed', error: error);
      startFailed = true;
    }
    lastNavStack = stackAfterStart(
      taskResult: lastNavStack,
      startFailed: startFailed,
      hasLocalUser: repository.myId != null,
      savedStack: repository.lastNavStack,
      homeRoute: homeRoute,
    );
    if (lastNavStack == null) return nextRoute;
    // Стек применит маршрутизатор по запросу навигации самого splash: пакет
    // сплэша через `duration` после возврата отсюда зовёт
    // pushReplacementNamed('') на собственном context. Заменять стек сразу
    // нельзя - splash покидает дерево, и запрос навигации приходит на
    // размонтированный context.
    navigator.restoreNavigationStackAfterSplash(lastNavStack);
    return '';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSplashScreen.withScreenRouteFunction(
      screenRouteFunction: () async {return await routeFunction(context);},
      animationDuration: const Duration(milliseconds: 200),
      duration: 1000,
      splash: Column(
        children: [
          Center(
            child: LottieBuilder.asset(
              lottieAsset,
              repeat: false,
            ),
          )
        ],
      ),
      splashIconSize: 400,
      pageTransitionType: PageTransitionType.fade,
    );
  }
}

