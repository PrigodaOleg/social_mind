// Общая обвязка Patrol-тестов (шаг 38).
//
// Запуск реального приложения (main() из lib/main.dart - Firebase, локальные
// уведомления, runApp(App())) внутри patrolTest, вход «Пустой пользователь»,
// навигация по доске, ожидания и поиск id моделей по дереву связей
// (списки/задачи/домены создаются через UI, id заранее не известны).
//
// Грабли, учтённые здесь:
//  - Splash-экран с Lottie-анимацией бесконечен: жёсткий pumpAndSettle после
//    запуска роняет тест по таймауту. Ждём виджеты через waitUntilVisible и
//    везде, где может идти анимация, - SettlePolicy.trySettle (пульс
//    подсветки задачи тоже бесконечен 2.5 с).
//  - POST_NOTIFICATIONS (Android 13+): право выдаётся обвязкой скрипта через
//    `pm grant` ДО первого запуска приложения - иначе диалог разрешений
//    пересоздаёт MainActivity и изолят теста гибнет (диагностика 16.12,
//    AGENTS.md). isPermissionDialogVisible здесь - страховка.
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

import 'package:kinnee/main.dart' as app;
import 'package:kinnee/notifications/notification_payload.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/pages/home.dart' show HomePage;

/// Запуск реального приложения: main() из lib/main.dart (инициализация
/// Firebase и локальных уведомлений, runApp(App)). Splash с Lottie
/// бесконечен - settle нельзя, ждём появление UI ожиданиями.
Future<void> launchApp(PatrolIntegrationTester $) async {
  await app.main();
  await $.pump();
  await dismissPermissionDialogIfVisible($);
}

/// Диалог разрешения POST_NOTIFICATIONS: обвязка скрипта выдаёт право заранее
/// (`pm grant`), поэтому диалог не должен появляться; если всё же появился -
/// выдаём «when in use» и продолжаем.
Future<void> dismissPermissionDialogIfVisible(PatrolIntegrationTester $) async {
  final visible = await $.platform.mobile.isPermissionDialogVisible(
    timeout: const Duration(seconds: 2),
  );
  if (visible) {
    await $.platform.mobile.grantPermissionWhenInUse();
  }
}

/// Вход «Пустой пользователь» (свежая установка: patrol удаляет пакет до и
/// после прогона - локального пользователя нет). Возвращает мою модель.
Future<User> loginBlankUser(PatrolIntegrationTester $) async {
  await $(Keys.loginBlankUserButton)
      .waitUntilVisible(timeout: const Duration(seconds: 60));
  await $(Keys.loginBlankUserButton).tap();
  // Шторка «сохранить креды»: стрелка пропускает и продолжает вход.
  await $(Keys.loginSaveCredentialsSkip)
      .waitUntilVisible(timeout: const Duration(seconds: 30));
  await $(Keys.loginSaveCredentialsSkip).tap();
  // Доска «Сводка» - признак выполненного входа.
  await $(HomePage.taskListsKey)
      .waitUntilVisible(timeout: const Duration(seconds: 60));
  return Repository.instance.me;
}

/// Нижний бар: вкладка «Сводка» (dashboard).
Future<void> openDashboard(PatrolIntegrationTester $) async {
  await $(Keys.navTab('dashboard')).tap(settlePolicy: SettlePolicy.trySettle);
}

/// «Сводка» → ⋮-меню → «Приглашения» (шаг 32-PR2: раздел приглашений живёт
/// в меню редких действий; детерминированно при любом состоянии групп).
Future<void> openInvitations(PatrolIntegrationTester $) async {
  await openDashboard($);
  await $(HomePage.moreMenuKey).tap(settlePolicy: SettlePolicy.trySettle);
  await $(Keys.dashboardInvitationsMenuItem)
      .tap(settlePolicy: SettlePolicy.trySettle);
}

/// Доска → «Все группы» → страница доменов.
Future<void> openDomains(PatrolIntegrationTester $) async {
  await openDashboard($);
  await $(HomePage.allGroupsKey).tap(settlePolicy: SettlePolicy.trySettle);
}

/// Доска → «Списки задач».
Future<void> openTaskLists(PatrolIntegrationTester $) async {
  await openDashboard($);
  await $(HomePage.taskListsKey).tap(settlePolicy: SettlePolicy.trySettle);
}

/// Поллинг [probe] до первого ненулевого значения (модель могла ещё не
/// доехать до локального хранилища / не сохраниться). null по истечении
/// [timeout] - ошибка теста.
Future<T> waitForValue<T extends Object>(
  PatrolIntegrationTester $,
  T? Function() probe, {
  Duration timeout = const Duration(seconds: 30),
  Duration step = const Duration(milliseconds: 500),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    T? value;
    try {
      value = probe();
    } catch (_) {
      // Ранний доступ к репозиторию/модели - молча ждём следующий шаг.
    }
    if (value != null) return value;
    if (DateTime.now().isAfter(deadline)) {
      fail('waitForValue: условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(step);
    await $.pump();
  }
}

/// id первого списка задач текущего пользователя (children пользователя;
/// smoke создаёт ровно один).
String? firstTaskListId(Repository repo) {
  for (final entry in repo.me.children.entries) {
    if (entry.value == 'TaskList') return entry.key;
  }
  return null;
}

/// id первого общего домена (не персонального) пользователя.
String? firstSharedDomainId(Repository repo) {
  for (final domainId in repo.me.domainsIds) {
    final domain = repo.getModel<Domain>(domainId);
    if (domain == null || domain.isPersonal) continue;
    return domainId;
  }
  return null;
}

/// id списка задач внутри домена (сценарий пары: список один).
String? taskListIdOfDomain(Repository repo, String domainId) {
  final domain = repo.getModel<Domain>(domainId);
  if (domain == null) return null;
  for (final entry in domain.children.entries) {
    if (entry.value == 'TaskList') return entry.key;
  }
  return null;
}

/// id задач списка (по дереву связей; UI не даёт id наружу).
List<String> taskIdsOfList(Repository repo, String taskListId) {
  final list = repo.getModel<TaskList>(taskListId);
  return list?.taskIds ?? const <String>[];
}

/// payload локального уведомления о задаче (формат интента релея: тап ведёт
/// в список задач с подсветкой - notification_navigation.dart).
String taskNotificationPayload({
  required String taskId,
  required String taskListId,
}) {
  return encodeNotificationPayload(NotificationPayload(
    type: 'task_assigned',
    modelId: taskId,
    taskListId: taskListId,
    domainId: '',
    actorId: '',
  ));
}

/// Тап по системному уведомлению с текстом [textContains]: уведомление
/// приезжает с задержкой (релей + FCM), шторка закрывается после тапа -
/// цикл повторяет «открыть шторку → тапнуть» до успеха.
Future<void> tapNotification(
  PatrolIntegrationTester $, {
  required String textContains,
  Duration timeout = const Duration(seconds: 90),
  Duration waitBetween = const Duration(seconds: 5),
}) async {
  final selector = Selector(textContains: textContains);
  final deadline = DateTime.now().add(timeout);
  while (true) {
    await $.pump();
    try {
      await $.platform.mobile.openNotifications();
      await $.platform.mobile.tapOnNotificationBySelector(
        selector,
        timeout: const Duration(seconds: 5),
      );
      return;
    } catch (_) {
      // Уведомления ещё нет в шторке - закрываем шторку и ждём.
      try {
        await $.platform.android.pressBack();
      } catch (_) {}
      if (DateTime.now().isAfter(deadline)) {
        fail('Уведомление с текстом "$textContains" не появилось за $timeout');
      }
      await Future<void>.delayed(waitBetween);
    }
  }
}

/// Отправить текст из сфокусированного текстового поля (Enter/Done) -
/// TextFormField тайла задачи отправляет переименование по onFieldSubmitted.
/// Результат не проверяем: факт переименования проверяет waitForValue по
/// модели в вызывающем тесте.
Future<void> submitFocusedTextField(PatrolIntegrationTester $) async {
  try {
    await $.tester.testTextInput.receiveAction(TextInputAction.done);
  } catch (_) {
    // Клиент ввода мог закрыться между enterText и submit - повтор не имеет
    // смысла, факт сохранения проверит вызывающий тест.
  }
}
