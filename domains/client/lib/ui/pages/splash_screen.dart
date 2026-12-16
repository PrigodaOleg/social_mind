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
      this.backgroundTask
    }
  );

  final String nextRoute;
  final String lottieAsset;
  final Repository repository;
  final Future<List<NavStackEntry>?> Function(Repository repository)? backgroundTask;

  get splash => null;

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
    try {
      // Фоновая задача старта может упасть или зависнуть на сетевых операциях,
      // но приложение обязано покинуть splash: таймаут возвращает управление,
      // дальше показывается либо восстановленный стек, либо логин.
      lastNavStack = await runTask().timeout(
        const Duration(seconds: 30),
        onTimeout: () => null,
      );
    } catch (error) {
      print('Splash background task failed: $error');
    }
    if (lastNavStack == null) return nextRoute;
    if (lastNavStack.isEmpty) return nextRoute;
    // Стек применит маршрутизатор по запросу навигации самого splash: пакет
    // сплеша через `duration` после возврата отсюда зовёт
    // pushReplacementNamed('') на собственном context. Заменять стек сразу
    // нельзя - splash покидает дерево, и запрос навигации приходит на
    // размонтированный context.
    navigator.restoreNavigationStackAfterSplash(lastNavStack);
    return '';
    // return await backgroundTask?.call(repository) ?? nextRoute;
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

