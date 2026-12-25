// Роль «партнёр» пары (шаг 38): вводит payload инициатора руками, принимает
// встречный domainJoin, в общем домене создаёт список, задачу и назначает
// инициатора исполнителем (инициатору уходит task_assigned). Дальше ждёт два
// живых уведомления от инициатора («выполнена», «снова в работе»), тапает по
// каждому в шторке и ждёт подсветку задачи.
//
// Прогон - только обвязкой: tool/run_patrol_pair.sh (прод, два устройства,
// сборка с --dart-define=PAIR_PAYLOAD после строки PATROL_PAYLOAD=... в логе
// инициатора).
import 'package:flutter/material.dart' show TextFormField;
import 'package:flutter_test/flutter_test.dart' show Timeout;
import 'package:patrol/patrol.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';

import 'common.dart';
import 'pair_body.dart';

void main() {
  patrolTest(
    'pair partner: знакомство по payload → domainJoin → список → задача → назначить → два пуша → тапы → подсветки',
    ($) async {
      final initiatorId = parsePairPayload();

      await launchApp($);
      await loginBlankUser($);
      final repo = Repository.instance;

      // Хранилища создаются в фоне после входа: без них отправка знакомства
      // не доезжает до remote (см. sendAcquaintanceWithRetry).
      await waitForStoragesReady($);

      // Знакомство: payload инициатора - руками в поле «Данные QR-кода».
      await openInvitations($);
      await sendAcquaintanceWithRetry(
        $,
        String.fromEnvironment('PAIR_PAYLOAD'),
      );

      // Инициатор принимает знакомство и создаёт общий домен - нам прилетает
      // domainJoin. Принимаем (кворум из одного согласия - создатель).
      await waitForIncomingInvitation($);
      await $(Keys.invitationAcceptButton).tap(settlePolicy: SettlePolicy.trySettle);

      // Общий домен → список задач.
      final domainId = await openSharedDomain($, repo);
      await $(Keys.domainAddTaskListTile)
          .tap(settlePolicy: SettlePolicy.trySettle);
      await $(Keys.dialogNameField)
          .waitUntilVisible(timeout: const Duration(seconds: 30));
      await $(Keys.dialogNameField).enterText(pairListTitle);
      await $(Keys.dialogSaveButton).tap(settlePolicy: SettlePolicy.trySettle);

      // Диалог открывает страницу списка задач.
      final listId = await waitForValue(
        $,
        () => taskListIdOfDomain(repo, domainId),
        timeout: const Duration(seconds: 30),
      );

      // Задача: FAB → переименовать в маркер.
      await $(Keys.taskCreateFab).tap(settlePolicy: SettlePolicy.trySettle);
      final taskId = await waitForValue(
        $,
        () {
          final ids = taskIdsOfList(repo, listId);
          return ids.isEmpty ? null : ids.first;
        },
        timeout: const Duration(seconds: 30),
      );
      await $(Keys.taskTile(taskId))
          .$(TextFormField)
          .enterText(pairTaskTitle, settlePolicy: SettlePolicy.trySettle, hideKeyboard: false);
      await submitFocusedTextField($);
      await waitForValue(
        $,
        () => repo.getModel<Task>(taskId)?.title == pairTaskTitle ? taskId : null,
        timeout: const Duration(seconds: 30),
      );

      // «Назначить»: шторка деталей, чип инициатора (id из payload), сохранить.
      await $(Keys.taskDetailsButton(taskId))
          .tap(settlePolicy: SettlePolicy.trySettle);
      await $(Keys.taskExecutorChip(initiatorId))
          .waitUntilVisible(timeout: const Duration(seconds: 60));
      await $(Keys.taskExecutorChip(initiatorId)).tap();
      await $(Keys.taskDetailsSaveButton).tap(settlePolicy: SettlePolicy.trySettle);
      await waitForValue(
        $,
        () => repo.getModel<Task>(taskId)?.executorId == initiatorId ? taskId : null,
        timeout: const Duration(seconds: 30),
      );

      // Инициатор получил task_assigned. Ждём его «выполнена» и «снова в
      // работе»: сворачиваемся, тапаем по каждому уведомлению в шторке,
      // после тапа - список задач с подсвеченной задачей.
      await $.platform.mobile.pressHome();
      await tapNotification($, textContains: pairTaskTitle, timeout: pairPushWait);
      await $(Keys.taskTile(taskId))
          .waitUntilVisible(timeout: const Duration(seconds: 30));

      await $.platform.mobile.pressHome();
      await tapNotification($, textContains: pairTaskTitle, timeout: pairPushWait);
      await $(Keys.taskTile(taskId))
          .waitUntilVisible(timeout: const Duration(seconds: 30));
    },
    tags: ['farm', 'pair', 'push'],
    timeout: pairTestTimeout,
  );
}
