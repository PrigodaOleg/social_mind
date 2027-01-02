import 'package:flutter/material.dart';
import 'app.dart';

import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';

import 'package:flutter_web_plugins/url_strategy.dart';

import 'notifications/push_notification_service.dart';
import 'repository/alpha_log.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Тайминг-инструментарий старта (шаг 16, Fold 7 test7): фриз на нативном
  // сплэше до первого кадра - без меток виновника не видно (инцидент
  // bliz.co: сеть резала Firebase, await initializeApp висел до первого
  // кадра). print, не dart:developer - developer.log в logcat
  // standalone-APK не доходит (урок фермы mesh).
  final startupWatch = Stopwatch()..start();
  void startupMark(String stage) {
    alphaLog('startup.mark', status: stage, count: startupWatch.elapsedMilliseconds);
  }

  startupMark('bindings');
  try {
    usePathUrlStrategy();
  } catch (error) {
    // PathUrlStrategy требует <base href> в index.html. Без него (например,
    // при локальной раздаче файлов без сборки с --base-href) работаем
    // с hash-стратегией вместо белого экрана.
    alphaLog('startup.url_strategy.failed', error: error);
  }
  startupMark('url strategy');
  try {
    final options = DefaultFirebaseOptions.currentPlatform;
    // БЕЗ name: Firebase.initializeApp создаёт дефолтный инстанс "[DEFAULT]",
    // который и ожидается всеми плагинами. name: options.projectId ломает
    // инициализацию на web (FirebaseError: bad-app-name), когда projectId
    // пуст (сборка без --dart-define), и создаёт не-дефолтный инстанс,
    // который не видят пакеты, запрашивающие дефолтное приложение.
    startupMark('before Firebase.initializeApp');
    await Firebase.initializeApp(options: options);
    startupMark('Firebase.initializeApp done');
    // Локальная инициализация уведомлений (права, плагин). Регистрация FCM
    // токена выполняется после логина (когда репозиторий знает myId) -
    // см. PushNotificationService.initOnLogin.
    await PushNotificationService.instance.initLocalNotifications();
    startupMark('local notifications done');
    // FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(true);
    // FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterError;
  } catch (error) {
    // Не прерываем запуск: приложение способно работать без удалённого
    // хранилища, иначе при ошибке инициализации Firebase пользователь
    // видит пустую страницу без какого-либо UI.
    alphaLog('startup.init.failed', error: error);
  }
  startupMark('runApp');
  runApp(const App());
}
