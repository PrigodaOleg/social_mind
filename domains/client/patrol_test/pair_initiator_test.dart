// Роль «инициатор» пары (шаг 38): печатает payload знакомства в лог
// (PATROL_PAYLOAD=...), принимает встречное знакомство, ждёт живой пуш
// task_assigned (партнёр назначил задачу), тапает по системному уведомлению,
// выполняет задачу и снимает выполнение (партнёру уходят два уведомления).
//
// Прогон - только обвязкой: tool/run_patrol_pair.sh (прод, два устройства).
import 'package:flutter_test/flutter_test.dart' show Timeout;
import 'package:patrol/patrol.dart';

import 'package:kinnee/repository/repository.dart';

import 'package:kinnee/ui/keys.dart';

import 'common.dart';
import 'pair_body.dart';

void main() {
  patrolTest(
    'pair initiator: знакомство → домен → пуш task_assigned → тап → подсветка → выполнить → снять',
    ($) async {
      await launchApp($);
      await loginBlankUser($);
      final repo = Repository.instance;

      // Payload знакомства: QR на странице приглашений; печатаем в лог для
      // обвязки (она соберёт партнёра с PAIR_PAYLOAD=<payload>). Хранилища
      // создаются в фоне после входа - payload несёт их координаты.
      await waitForStoragesReady($);
      await openInvitations($);
      await $(Keys.invitationShowMyQrButton)
          .tap(settlePolicy: SettlePolicy.trySettle);
      final payload = InvitationService(Repository.instance).acquaintanceQrPayload();
      print('PATROL_PAYLOAD=$payload');

      // Партнёр вводит payload руками и отправляет знакомство: ждём входящее.
      await waitForIncomingInvitation($);
      await $(Keys.invitationAcceptButton).tap(settlePolicy: SettlePolicy.trySettle);

      // Принятие: контакт + общий домен + domainJoin партнёру. Домен приедет
      // синком - он же признак, что партнёр может назначать задачу.
      await openSharedDomain($, repo);

      // Живой пуш task_assigned от партнёра (назначение задачи). Приложение
      // оставляем как есть: приём пуша работает и в форграунде.
      await $.platform.mobile.pressHome();
      await tapNotification($, textContains: pairTaskTitle, timeout: pairPushWait);

      // Тап ведёт в /tasklist/<id>?highlightTaskId=<taskId>; задача к этому
      // моменту приехала синком - берём её id из репозитория и ждём тайл.
      final taskId = await waitForValue(
        $,
        () {
          for (final domainId in repo.me.domainsIds) {
            final domain = repo.getModel<Domain>(domainId);
            if (domain == null || domain.isPersonal) continue;
            for (final entry in domain.children.entries) {
              if (entry.value != 'TaskList') continue;
              final ids = taskIdsOfList(repo, entry.key);
              if (ids.isNotEmpty) return ids.first;
            }
          }
          return null;
        },
        timeout: const Duration(seconds: 60),
      );
      await $(Keys.taskTile(taskId))
          .waitUntilVisible(timeout: const Duration(seconds: 30));

      // «Выполнить» → партнёру уходит task_completed.
      await $(Keys.taskCheckbox(taskId)).tap(settlePolicy: SettlePolicy.trySettle);
      await waitForValue(
        $,
        () => repo.getModel<Task>(taskId)?.isCompleted == true ? taskId : null,
        timeout: const Duration(seconds: 30),
      );

      // «Снять выполнение» → партнёру уходит task_completed («снова в работе»).
      await $(Keys.taskCheckbox(taskId)).tap(settlePolicy: SettlePolicy.trySettle);
      await waitForValue(
        $,
        () => repo.getModel<Task>(taskId)?.isCompleted == false ? taskId : null,
        timeout: const Duration(seconds: 30),
      );
    },
    tags: ['farm', 'pair', 'push'],
    timeout: pairTestTimeout,
  );
}
