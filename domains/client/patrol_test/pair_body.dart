// Тело сценария «пара» (шаг 38, теги farm/pair/push): знакомство вводом
// payload руками, общий домен, список задач, задача, «назначить», живые пуши
// через прод-релей с тапом по системному уведомлению и подсветкой задачи.
//
// Роли - отдельными entrypoint-файлами (pair_initiator_test.dart /
// pair_partner_test.dart): оба процесса делят kernel-кэш, роль через
// dart-define разъехаться не может (как в integration_test/acquaintance_*).
// Payload знакомства инициатор печатает в лог строкой PATROL_PAYLOAD=... -
// обвязка tool/run_patrol_pair.sh передаёт его партнёру через
// --dart-define=PAIR_PAYLOAD, поэтому сборки строго последовательны.
//
// Константы-маркеры ниже общие для обеих ролей (один код - один бандл).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart'
    show Timeout, fail, expect, isNotEmpty, isNotNull, find;
import 'package:patrol/patrol.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/repository/invitations.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/pages/home.dart' show HomePage;

import 'common.dart';

/// Имя списка задач в общем домене (партнёр вводит в диалоге).
const pairListTitle = 'Patrol pair list';

/// Название задачи-маркера: оно же заголовок системных уведомлений -
/// селектор шторки у обеих ролей.
const pairTaskTitle = 'Patrol pair task';

/// Ожидание живого пуша (релей + FCM): 60-90 с по сценарию.
const pairPushWait = Duration(seconds: 90);

/// Ожидание чужих действий по знакомству/домену. Партнёрская сборка стартует
/// после строки PATROL_PAYLOAD в логе инициатора (последовательные Gradle-
/// сборки - AGENTS.md), поэтому ожидание инициатора перекрывает сборку и
/// вход партнёра (минуты, не секунды).
const pairCounterpartWait = Duration(minutes: 10);

/// Таймаут всего patrolTest пары: встречные ожидания (до 10 мин) + два
/// ожидания пушей + UI-действия. Дефолтный 10-минутный тестовый таймаут
/// флакует на холодных сборках.
const pairTestTimeout = Timeout(Duration(minutes: 30));

/// Проверить, что PAIR_PAYLOAD передан и разбирается (роль партнёра).
String parsePairPayload() {
  const payload = String.fromEnvironment('PAIR_PAYLOAD');
  expect(payload, isNotEmpty,
      reason: 'PAIR_PAYLOAD не задан: партнёр собирается обвязкой '
          'tool/run_patrol_pair.sh после появления PATROL_PAYLOAD в логе '
          'инициатора');
  final parsed = InvitationService.parseAcquaintanceQr(payload);
  expect(parsed, isNotNull,
      reason: 'PAIR_PAYLOAD не разобрался как payload знакомства');
  expect(parsed!.storageKey, isNotEmpty,
      reason: 'payload без storageKey: инициатор напечатал его до готовности '
          'хранилищ (см. waitForStoragesReady)');
  return parsed.userId;
}

/// Фоновое создание хранилищ после входа (initRemoteStorages +
/// createUserRemoteStorages против прода): payload знакомства несёт
/// storageKey инициатора - печатать его можно только после готовности.
/// Строгий признак - canReadRegistries (authLogin + .info/connected):
/// connectedStorages.isNotEmpty истин уже до init/auth, а raw-запись
/// знакомства без готового транспорта молча не доезжает (ферма 25.12).
Future<void> waitForStoragesReady(PatrolIntegrationTester $) async {
  await waitForValue(
    $,
    () => Repository.instance.connectedStorages.values
            .any((storage) => storage.canReadRegistries)
        ? true
        : null,
    timeout: const Duration(minutes: 3),
  );
}

/// Отправить знакомство с ретраем: хранилища создаются в фоне после входа,
/// и ранняя отправка молча не доезжает до remote (исход «ошибка» в строке
/// P0-8). Крутим «Отправить знакомство», пока строка исхода не покажет
/// успешную отправку (ферма 25.12: приглашение из преждевременной отправки
/// так и не появилось в инбоксе инициатора).
Future<void> sendAcquaintanceWithRetry(
  PatrolIntegrationTester $,
  String payload,
) async {
  await $(Keys.invitationQrDataField).enterText(payload);
  // Зонд (диагностика фермы 25.12): текст поля обязан совпасть с payload
  // дословно - расхождение даёт parse-null в bloc без единой печати и без
  // строки исхода (SnackBar «QR-код не распознан»).
  final fieldText =
      $.tester.widget<TextField>($(Keys.invitationQrDataField)).controller?.text ?? '';
  // ignore: avoid_print
  print('PATROL_FIELD_LEN=${fieldText.length} (payload ${payload.length})');
  expect(fieldText, payload,
      reason: 'enterText не положил payload в поле дословно');
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  while (true) {
    await $(Keys.invitationSendAcquaintanceButton)
        .tap(settlePolicy: SettlePolicy.trySettle);
    // Строка исхода появляется после попытки (успех или ошибка).
    final waitStart = DateTime.now();
    while (!$(Keys.invitationSendOutcomeRow).exists &&
        DateTime.now().difference(waitStart) < const Duration(seconds: 45)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await $.pump();
    }
    if ($(Keys.invitationSendOutcomeRow)
        .$(find.byIcon(Icons.check_circle))
        .exists) {
      return;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Знакомство не отправилось за 3 минуты: исход отправки не успешный');
    }
    await Future<void>.delayed(const Duration(seconds: 5));
    await $.pump();
  }
}

/// Ждать входящее приглашение (знакомство или domainJoin): синк привозит его
/// в фоне, список входящих обновляется по кнопке «Обновить» - тапаем её в
/// цикле, пока не появится кнопка «Принять».
Future<void> waitForIncomingInvitation(
  PatrolIntegrationTester $, {
  Duration timeout = pairCounterpartWait,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    await $.pump();
    if ($(Keys.invitationAcceptButton).exists) return;
    if ($(Keys.invitationRefreshButton).exists) {
      await $(Keys.invitationRefreshButton)
          .tap(settlePolicy: SettlePolicy.trySettle);
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Входящее приглашение не появилось за $timeout');
    }
    await Future<void>.delayed(const Duration(seconds: 3));
  }
}

/// Открыть общий домен плиткой группы на «Сводке» (шаг 32-PR2: строка
/// группы ведёт прямо в домен; id из дерева связей - знакомство создаёт
/// ровно один общий домен, персональных доменов у «пустого пользователя»
/// нет).
Future<String> openSharedDomain(PatrolIntegrationTester $, Repository repo) async {
  final domainId = await waitForValue($, () => firstSharedDomainId(repo),
      timeout: pairCounterpartWait);
  await openDashboard($);
  await $(HomePage.groupKey(domainId))
      .waitUntilVisible(timeout: const Duration(seconds: 30));
  await $(HomePage.groupKey(domainId))
      .tap(settlePolicy: SettlePolicy.trySettle);
  return domainId;
}
