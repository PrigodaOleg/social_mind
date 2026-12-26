// Первый Patrol-сценарий-эталон (шаг 38): знакомство -> общий домен ->
// список задач -> задача -> уведомление -> тап по уведомлению -> подсветка.
//
// Одно устройство, одна пара свежих prod-аккаунтов на прогон: устройство
// A показывает QR (payload тест передает партнеру сам — так пара не зависит
// от камеры и расположения устройств, уточнение раздела 9 дизайна шага 38),
// устройство B вводит payload руками в то же поле, что и живой пользователь.
//
// Уведомление — уровень P0 дизайна: локальный показ тем же API, что
// реальный пуш (PushNotificationService.showEvent + payload из
// encodePushDataPayload), БЕЗ релея/FCM. Живой пуш (релей) этому сценарию
// не гейтит и не нужен: тап, диплинк /tasklist/<id>?highlightTaskId= и
// пульс-подсветка — продуктовые (шаг 36).
//
// Тег smoke: джоба CI patrol-test гоняет именно его.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:patrol/patrol.dart';
import 'package:uuid/uuid.dart';
import 'common.dart';

void main() {
  patrolTest(
    'smoke: acquaintance -> shared domain -> task list -> task -> notification tap',
    timeout: const Timeout(Duration(minutes: 25)),
    tags: ['smoke', 'android'],
    ($) async {
      // Свежие аккаунты на каждый прогон: прод-бэкенд (решение 3),
      // коллизии регистраций исключены длиной суффикса.
      final runId = const Uuid().v4().substring(0, 12);
      final aName = 'PatrolA-$runId';
      final bName = 'PatrolB-$runId';
      final aSecret = 'patrol-secret-A-$runId';
      final bSecret = 'patrol-secret-B-$runId';
      final listTitle = 'Patrol list $runId';
      final taskTitle = 'Patrol task $runId';
      final notificationTitle = 'Patrol notification $runId';

      // ------------------------------------------------- Фаза 1: A (QR) --
      await startApp($);
      final aId = await registerNewUser($, name: aName, secret: aSecret);

      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsShowMyQrButton).tap();
      // QR на экране — payload тот же, что и в QR: строим продуктовой
      // функцией (детерминирован от me) и отдаем «партнеру».
      final payload =
          InvitationService(Repository.instance).acquaintanceQrPayload();
      expect(
        InvitationService.parseAcquaintanceQr(payload),
        isNotNull,
        reason: 'QR payload must be parseable: $payload',
      );
      await goHome($);
      await logout($);

      // --------------------------------- Фаза 2: B (ввод payload руками) --
      final bId = await registerNewUser($, name: bName, secret: bSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsPayloadField).enterText(payload);
      await $(UiKeys.invitationsSendAcquaintanceButton).tap();
      // Честный исход отправки (P0-8): галочка появляется только после
      // подтверждения записи сервером.
      await $(Icons.check_circle)
          .waitUntilVisible(timeout: const Duration(seconds: 120));
      await goHome($);
      await logout($);

      // ---------------- Фаза 3: A (принять знакомство -> домен) -----------
      await loginExistingUser($, id: aId, secret: aSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsRefreshButton).tap();
      // scrollTo: карточка может быть ниже первого экрана ListView.
      await $(UiKeys.invitationsAcceptButton).scrollTo();
      await $(UiKeys.invitationsAcceptButton).tap();

      // Общий домен создан (модель уровня).
      String? domainId;
      final gotDomain = await waitFor(
        $,
        () async {
          final me = Repository.instance.me;
          if (me.domainsIds.isEmpty) return false;
          final domain = await Repository.instance.getModelNow<Domain>(me.domainsIds.first);
          if (domain == null) return false;
          domainId = domain.id;
          return domain.participantsIds.contains(aId) &&
              domain.participantsIds.contains(bId);
        },
        timeout: const Duration(seconds: 120),
      );
      expect(gotDomain, isTrue, reason: 'shared domain was not created');
      await goHome($);
      await logout($);

      // ------------------- Фаза 4: B (войти в общий домен) ----------------
      // B должен присоединиться ДО назначения исполнителя: чип в шторке
      // деталей строится из MemberProfile B — маскированной копии профиля
      // в домене, которую публикует только сам B при входе (экспонирование).
      await loginExistingUser($, id: bId, secret: bSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsRefreshButton).tap();
      // domainJoin-приглашение в инбоксе B; карточка может быть ниже
      // первого экрана ListView — scrollTo перед тапом (не hit-testable
      // за пределами вьюпорта, 25.12).
      // Присоединение: тап в КАЖДОЙ попытке (попытка без тапа длиной в
      // idle-окно SDK оставляла транспорт отключенным — canReadIncoming
      // ложь, bloc молча отдавал «offline», 25.12). Перед тапом будим
      // транспорт; guard идемпотентности продукта разрешает повтор,
      // если join не завершился (кнопка остается у pending-приглашения).
      var bJoined = false;
      for (var attempt = 0; attempt < 3 && !bJoined; attempt++) {
        await ensureRemoteReady($);
        if ($(UiKeys.invitationsAcceptButton).exists) {
          await $(UiKeys.invitationsAcceptButton).scrollTo();
          await $(UiKeys.invitationsAcceptButton).tap();
        }
        bJoined = await waitFor(
          $,
          () async => Repository.instance.me.domainsIds.contains(domainId),
          timeout: const Duration(seconds: 40),
        );
      }
      expect(bJoined, isTrue, reason: 'B did not join the shared domain');
      await goHome($);
      await logout($);

      // -------------- Фаза 5: A (список, задача, исполнитель B) -----------
      // Подписка на User-модель B с sync-листенером: чужая модель без
      // подписки не скачивается; пригодится шторке и метке исполнителя.
      await loginExistingUser($, id: aId, secret: aSecret);
      final syncListenerId =
          Repository.instance.addSyncListener((id, item) {}, (a, b) {});
      Repository.instance.getModel<User>(bId, syncListenerId);
      // Плитка группы на «Сводке» открывает содержимое домена напрямую.
      await $(HomePage.groupKey(domainId!)).tap();
      await $(UiKeys.domainAddTaskListTile).tap();
      await $(UiKeys.newTaskListNameField).enterText(listTitle);
      await $(UiKeys.newTaskListCreateButton).tap();

      // Страница списка открылась автоматически; список в домене (модель).
      String? listId;
      final gotList = await waitFor(
        $,
        () async {
          final domain = await Repository.instance.getModelNow<Domain>(domainId!);
          final taskListChild = domain?.children.entries
              .where((e) => e.value == 'TaskList')
              .map((e) => e.key)
              .firstOrNull;
          if (taskListChild == null) return false;
          final list = await Repository.instance.getModelNow<TaskList>(taskListChild);
          if (list == null) return false;
          listId = list.id;
          return list.title == listTitle;
        },
        timeout: const Duration(seconds: 60),
      );
      expect(gotList, isTrue, reason: 'task list was not created in domain');

      await $(UiKeys.taskListAddTaskFab).tap();
      // Новая задача — единственный TextField страницы, фокус сразу.
      // hideKeyboard: false — иначе Patrol снимает фокус и закрывает
      // TextInputConnection до submit, и performAction молча отбрасывается
      // (PatrolBinding не регистрирует testTextInput; паттерн @debugger).
      await $(TextField).enterText(taskTitle, hideKeyboard: false);
      // Название сохраняется по IME done (TaskSubmitionRequested).
      await $.tester.testTextInput.receiveAction(TextInputAction.done);
      await $.pump();
      // IME done снимает фокус: если фокус остался — action не дошёл.
      final titleField = $.tester.state<EditableTextState>(
        find.descendant(
          of: $(TextField).first,
          matching: find.byType(EditableText),
          matchRoot: true,
        ),
      );
      expect(titleField.widget.focusNode.hasFocus, isFalse,
          reason: 'IME done did not reach onFieldSubmitted');

      String? taskId;
      final gotTask = await waitFor(
        $,
        () async {
          // Задачи списка живут в карте tasks (TaskList.addTask), не в children.
          final list = await Repository.instance.getModelNow<TaskList>(listId!);
          final taskChild = list?.tasks.entries
              .where((e) => e.value == 'Task')
              .map((e) => e.key)
              .firstOrNull;
          if (taskChild == null) return false;
          final task = await Repository.instance.getModelNow<Task>(taskChild);
          if (task == null) return false;
          taskId = task.id;
          return task.title == taskTitle;
        },
        timeout: const Duration(seconds: 60),
      );
      expect(gotTask, isTrue, reason: 'task was not created');

      // Профиль B (MemberProfile в домене) локально? Чип исполнителя
      // строится из него; он приехал, когда B входил в домен (фаза 4).
      final bProfileLocal = await waitFor(
        $,
        () async =>
            (await Repository.instance.getModelNow<MemberProfile>(
                Exposition.profileId(bId, domainId!))) !=
            null,
        timeout: const Duration(seconds: 120),
      );
      expect(bProfileLocal, isTrue,
          reason: "B's member profile did not arrive locally");

      // Назначить исполнителя B в шторке деталей.
      await $(UiKeys.taskDetailsButton).tap();
      // Чип исполнителя — имя B (из MemberProfile).
      await $(bName).waitUntilVisible(timeout: const Duration(seconds: 120));
      await $(bName).tap();
      await $(UiKeys.taskDetailsSaveButton).tap();

      final assigned = await waitFor(
        $,
        () async {
          final task = await Repository.instance.getModelNow<Task>(taskId!);
          return task?.executorId == bId;
        },
        timeout: const Duration(seconds: 60),
      );
      expect(assigned, isTrue, reason: 'executor was not assigned');
      await goHome($);
      await logout($);

      // ---------------- Фаза 6: B (вход, уведомление, подсветка) ----------
      await loginExistingUser($, id: bId, secret: bSecret);

      // Задача доехала до B (синк кластера домена; B уже участник — фаза 4).
      final taskArrived = await waitFor(
        $,
        () async {
          final task = await Repository.instance.getModelNow<Task>(taskId!);
          return task != null && task.executorId == bId;
        },
        timeout: const Duration(seconds: 180),
      );
      expect(taskArrived, isTrue,
          reason: 'assigned task did not reach B through sync');

      // P0-уведомление: локальный показ тем же API, что и реальный пуш,
      // с тем же payload (kind/modelId/domainId/taskListId), что кладет
      // релей в data FCM. Без релея — детерминированно (решение 6).
      await PushNotificationService.instance.showEvent(
        title: notificationTitle,
        body: taskTitle,
        payload: PushNotificationService.encodePushDataPayload({
          'kind': 'task_assigned',
          'modelId': taskId,
          'domainId': domainId,
          'actorId': aId,
          'taskListId': listId,
        }),
      );
      await $.pump();

      // Killer use case Patrol: сворачиваем приложение, открываем шторку,
      // тапаем по системному уведомлению.
      await $.platform.mobile.pressHome();
      await $.platform.mobile.openNotifications();
      await $.platform.mobile.tapOnNotificationBySelector(
        Selector(textContains: notificationTitle),
      );

      // Диплинк /tasklist/<id>?highlightTaskId=<taskId> (шаг 36): список
      // открыт, тайл задачи пульсирует подсветкой (2.5 с от открытия).
      await $(UiKeys.taskTileHighlight)
          .waitUntilVisible(timeout: const Duration(seconds: 20));
      expect($(taskTitle).visible, isTrue,
          reason: 'highlighted task tile must show the task title');
    },
  );
}
