// P0 smoke (шаг 38, тег `smoke`): локальное уведомление с payload задачи →
// сворачивание приложения → тап по системному уведомлению в шторке →
// список задач с подсвеченной задачей. Пуш-инфраструктура не нужна:
// уведомление показывает приложение через существующий путь плагина
// (PushNotificationService.showNotificationForTest - единственная
// @visibleForTesting-обёртка шага).
//
// Прогон одной командой:
//   PATH="$HOME/.pub-cache/bin:$PATH" patrol test \
//     --target patrol_test/notification_tap_test.dart --tags smoke -d <device>
// На эмуляторе CI и на устройствах фермы бэкенд - прод со свежими
// аккаунтами (решение шага 38); приложение поддерживает эмуляторы Firebase
// только в integration_test-харнессах (useEmulator в lib/ нет).
import 'package:flutter/material.dart' show TextFormField;
import 'package:patrol/patrol.dart';

import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/repository.dart';

import 'package:kinnee/ui/keys.dart';

import 'common.dart';

/// Маркер задачи: он же текст (заголовок) уведомления - селектор шторки.
const smokeTaskTitle = 'patrol smoke task';

void main() {
  patrolTest(
    'smoke: уведомление → тап по системному уведомлению → подсвеченная задача',
    ($) async {
      await launchApp($);
      await loginBlankUser($);

      final repo = Repository.instance;

      // Список задач: доска → «Списки задач» → FAB (список с дефолтным именем).
      await openTaskLists($);
      await $(Keys.taskListCreateFab).tap(settlePolicy: SettlePolicy.trySettle);
      final listId = await waitForValue(
        $,
        () => firstTaskListId(repo),
        timeout: const Duration(seconds: 30),
      );

      // Открыть созданный список.
      await $(Keys.taskListCard(listId))
          .waitUntilVisible(timeout: const Duration(seconds: 30));
      await $(Keys.taskListCard(listId)).tap(settlePolicy: SettlePolicy.trySettle);

      // Задача: FAB добавляет тайл с пустым названием.
      await $(Keys.taskCreateFab).tap(settlePolicy: SettlePolicy.trySettle);
      String firstTaskId() {
        final ids = taskIdsOfList(repo, listId);
        return ids.isEmpty ? '' : ids.first;
      }

      final taskId = await waitForValue(
        $,
        () {
          final id = firstTaskId();
          return id.isEmpty ? null : id;
        },
        timeout: const Duration(seconds: 30),
      );

      // Переименовать задачу в маркер: поле тайла в фокусе (autofocus).
      await $(Keys.taskTile(taskId))
          .$(TextFormField)
          .enterText(smokeTaskTitle, settlePolicy: SettlePolicy.trySettle, hideKeyboard: false);
      await submitFocusedTextField($);
      await waitForValue(
        $,
        () => repo.getModel<Task>(taskId)?.title == smokeTaskTitle
            ? smokeTaskTitle
            : null,
        timeout: const Duration(seconds: 30),
      );

      // Локальное уведомление с payload этой задачи (тот же путь, что у
      // форграунд-пушей: канал kinnee_events, payload для маршрутизации тапа).
      // Обёртка @visibleForTesting - единственное разрешённое изменение
      // прод-кода уведомлений (шаг 38); patrol_test/ анализатором «тестом»
      // не считается, поэтому предупреждение глушим осознанно.
      await dismissPermissionDialogIfVisible($);
      // ignore: invalid_use_of_visible_for_testing_member
      await PushNotificationService.instance.showNotificationForTest(
        title: smokeTaskTitle,
        body: 'smoke',
        payload: taskNotificationPayload(taskId: taskId, taskListId: listId),
      );

      // Свернуть приложение, открыть шторку, тапнуть по уведомлению.
      await $.platform.mobile.pressHome();
      await tapNotification($, textContains: smokeTaskTitle);

      // Приложение вернулось на /tasklist/<id>?highlightTaskId=<taskId>:
      // тайл задачи виден (ключ с id задачи существует только здесь).
      await $(Keys.taskTile(taskId))
          .waitUntilVisible(timeout: const Duration(seconds: 30));
    },
    tags: ['smoke'],
  );
}
