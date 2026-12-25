// Обвязка Patrol-тестов: запуск РЕАЛЬНОГО приложения (main() без runApp) и
// общие пользовательские действия (регистрация, вход, выход).
//
// Приложение под тестом собирается с entrypoint'ом test_bundle.dart
// (генерирует patrol_cli), поэтому lib/main.dart не выполняется: Firebase,
// локальные уведомления и корневой виджет App инициализируем здесь — по
// инструкции Patrol «Initializing app inside a test»:
//   - без WidgetsFlutterBinding.ensureInitialized() (его делает patrolTest);
//   - вместо runApp() — $.pumpWidget();
//   - FlutterError.onError не трогаем.
//
// Селекторы — только по ключам из lib/ui/keys.dart (шаг 38, D5); текст —
// только для содержимого, которое придумывает сам тест (имена, заголовки).
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart' show fail;
import 'package:kinnee/app.dart';
import 'package:kinnee/firebase_options.dart';
import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:patrol/patrol.dart';

/// Ожидание [predicate] с прокачкой кадров; false по таймауту.
/// Сетевые ожидания (синк, регистрация аккаунтов) — не UI: чистые Future
/// с паузами, pump в цикле держит кадры живыми.
Future<bool> waitFor(
  PatrolIntegrationTester $,
  Future<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 60),
  Duration step = const Duration(milliseconds: 500),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await predicate()) return true;
    await Future<void>.delayed(step);
    await $.pump();
  }
  return false;
}

/// Удаленное хранилище по умолчанию (Prod Firebase) готово: аккаунт
/// зарегистрирован/авторизован, соединение установлено.
Future<bool> remoteReady(Repository repo) async {
  final storage = repo.connectedStorages['FirebaseRealtimeDatabase'];
  return storage?.isReady ?? false;
}

/// Запуск реального приложения: splash -> логин (свежая установка).
Future<void> startApp(PatrolIntegrationTester $) async {
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  } catch (error) {
    // Как в main(): запуск не прерываем — приложение работает и без
    // удаленного хранилища.
    print('patrol: Firebase init failed: $error');
  }
  // Локальные уведомления: канал + право (право уже выдано
  // MainActivityTest через UiAutomation до старта Dart-теста — см.
  // комментарий там).
  await PushNotificationService.instance.initLocalNotifications();

  await $.pumpWidget(const App());
  // Splash (~1.2 с) -> логин. Lottie и пульс подсветки не дают
  // pumpAndSettle закончиться — ждем явными pump'ами.
  await $(UiKeys.loginNewUserButton)
      .waitUntilVisible(timeout: const Duration(seconds: 60));
}

/// Регистрация нового пользователя через UI («Новый пользователь»).
/// Учетка prod-хранилища создается в фоне после перехода на доску — ждем
/// готовность remote. Возвращает id пользователя.
Future<String> registerNewUser(
  PatrolIntegrationTester $, {
  required String name,
  required String secret,
}) async {
  await $(UiKeys.loginNewUserButton).tap();
  await $(UiKeys.createUserNameField).enterText(name);
  await $(UiKeys.createUserSecretField).enterText(secret);
  await $(UiKeys.createUserFinishButton).tap();
  await $(UiKeys.saveCredentialsContinueButton).tap();

  // Local-first: доска появляется сразу, учетки хранилищ — в фоне.
  await $(UiKeys.homeInvitationsTile)
      .waitUntilVisible(timeout: const Duration(seconds: 60));
  final repo = Repository.instance;
  final ready = await waitFor($, () => remoteReady(repo),
      timeout: const Duration(seconds: 120));
  if (!ready) {
    fail('patrol: remote storage was not ready after registration of $name');
  }
  return repo.me.id;
}

/// Вход существующего пользователя через UI (ID + секрет).
Future<void> loginExistingUser(
  PatrolIntegrationTester $, {
  required String id,
  required String secret,
}) async {
  await $(UiKeys.loginExistingUserButton).tap();
  await $(UiKeys.loginExistingIdField).enterText(id);
  await $(UiKeys.loginExistingSecretField).enterText(secret);
  await $(UiKeys.loginExistingSubmitButton).tap();

  await $(UiKeys.homeInvitationsTile)
      .waitUntilVisible(timeout: const Duration(seconds: 120));
  final repo = Repository.instance;
  final ready = await waitFor($, () => remoteReady(repo),
      timeout: const Duration(seconds: 120));
  if (!ready) {
    fail('patrol: remote storage was not ready after login of $id');
  }
}

/// Выход через плитку «Выход» на доске.
Future<void> logout(PatrolIntegrationTester $) async {
  // Дебаунс синка — 5 с: дождаться пустой исходящей очереди ДО выхода,
  // иначе неуспех(шие) правки этого пользователя уезжают в очереди СЛЕДУЮЩЕЙ
  // сессии (очередь синка глобальна на процесс; чужая User-модель
  // отвергается правилами и откатывает всю пачку — найдено сценарием 25.12).
  await waitFor($, () async => Repository.instance.pendingChangesCount == 0,
      timeout: const Duration(seconds: 30));
  // Таймаут очереди — не повод продолжать: неуспех(шие) правки уехали бы в
  // следующую сессию (очередь глобальна), ломая её синк чужими моделями.
  final pending = Repository.instance.pendingChangesCount;
  if (pending != 0) {
    fail('patrol: sync queue not empty before logout ($pending changes left)');
  }
  await $(UiKeys.homeLogoutTile).tap();
  await $(UiKeys.loginNewUserButton)
      .waitUntilVisible(timeout: const Duration(seconds: 60));
}

/// Соединение, закрытое SDK за простой (idle 60 с без подписок), оживает
/// только киком (goOnline + listen-проба). Перед нативными действиями,
/// требующими транспорта (тап по pending-приглашению = raw-запись),
/// убеждаемся в готовности и будим хранилища.
Future<void> ensureRemoteReady(PatrolIntegrationTester $) async {
  final repo = Repository.instance;
  if (await remoteReady(repo)) return;
  repo.wakeRemoteStorages();
  if (!await waitFor($, () => remoteReady(repo),
      timeout: const Duration(seconds: 30))) {
    fail('patrol: remote storage did not wake before the tap');
  }
}

/// Вернуться на доску с вложенного экрана (системный back): страницы
/// вкладок не меняют стек на home — back'и до появления доски (максимум
/// 5, глубже сценарий не уходит).
Future<void> goHome(PatrolIntegrationTester $) async {
  for (var i = 0; i < 5; i++) {
    if ($(UiKeys.homeLogoutTile).exists) {
      await $(UiKeys.homeLogoutTile)
          .waitUntilVisible(timeout: const Duration(seconds: 15));
      return;
    }
    await $.platform.android.pressBack();
    await $.pump(const Duration(milliseconds: 500));
  }
  fail('patrol: could not return to the board via back navigation');
}
