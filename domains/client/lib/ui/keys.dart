import 'package:flutter/material.dart';

// Ключи виджетов пользовательского сценария для Patrol-тестов (patrol_test/).
//
// Правило (шаг 38): ключ ставится ТОЛЬКО у виджетов сценария, без
// рефакторинга самих виджетов; селекторы тестов - по ключам, текст - только
// для системного UI (содержимое уведомлений). Состав ключей - исчерпывающий
// список в AGENTS.md, раздел «Patrol-тесты»; при смене интерфейса меняются
// и ключи.
class Keys {
  Keys._();

  // Логин (LoginPage, SaveUserCredentialsPage).
  /// Кнопка «Пустой пользователь» - вход без имени, свежий аккаунт.
  static const loginBlankUserButton = Key('login_blank_user_button');

  /// Пропуск шторки сохранения кредов (стрелка) - продолжение входа.
  static const loginSaveCredentialsSkip = Key('login_save_credentials_skip');

  // Доска «Сводка»: у страницы свои стабильные якоря (HomePage.taskListsKey,
  // HomePage.groupKey(domainId), HomePage.allGroupsKey, HomePage.moreMenuKey) —
  // сценарий пользуется ими напрямую. Свои ключи — только там, где якоря нет:
  // пункт «Приглашения» в ⋮-меню (раздел приглашений убран из доски шагом
  // 32-PR2, живёт в меню редких действий).
  static const dashboardInvitationsMenuItem = Key('dashboard_invitations_menu_item');

  // Нижний бар каркаса (NavTabBar): вкладка по id реестра (timeline, dashboard).
  static Key navTab(String tabId) => Key('nav_tab_$tabId');

  // Домены (DomainListPage, DomainContentPage).
  /// FAB «создать домен» (диалог имени - общие ключи dialog*).
  static const domainCreateFab = Key('domain_create_fab');

  /// Карточка домена в списке (по id - домен создан знакомством, id заранее
  /// не известен).
  static Key domainCard(String domainId) => Key('domain_card_$domainId');

  /// Плитка «добавить список задач» внутри домена.
  static const domainAddTaskListTile = Key('domain_add_task_list_tile');

  // Списки задач и задачи (TaskListsPage, TaskListPage, TaskListTile).
  /// FAB «создать список задач» на странице всех списков.
  static const taskListCreateFab = Key('task_list_create_fab');

  /// Карточка списка задач (по id - список создан через UI, id заранее
  /// не известен).
  static Key taskListCard(String taskListId) => Key('task_list_card_$taskListId');

  /// FAB «добавить задачу» на странице списка задач.
  static const taskCreateFab = Key('task_create_fab');

  /// Тайл задачи (по id задачи); тайл подсвечивается после тапа по
  /// уведомлению (highlightTaskId).
  static Key taskTile(String taskId) => Key('task_tile_$taskId');

  /// Чекбокс задачи: «выполнить» / «снять выполнение».
  static Key taskCheckbox(String taskId) => Key('task_checkbox_$taskId');

  /// Кнопка деталей задачи (шторка: исполнитель, дедлайн, время).
  static Key taskDetailsButton(String taskId) => Key('task_details_button_$taskId');

  // Шторка деталей задачи (TaskDetailsSheet).
  /// Чип кандидата в исполнители (по id пользователя).
  static Key taskExecutorChip(String userId) => Key('task_executor_chip_$userId');

  /// Кнопка сохранения шторки деталей.
  static const taskDetailsSaveButton = Key('task_details_save_button');

  // Диалоги ввода имени (домен, список задач) - общий паттерн.
  static const dialogNameField = Key('dialog_name_field');
  static const dialogSaveButton = Key('dialog_save_button');

  // Приглашения (InvitationPage).
  /// «Показать мой QR» - payload знакомства инициатора.
  static const invitationShowMyQrButton = Key('invitation_show_my_qr_button');

  /// Поле ручного ввода «Данные QR-кода собеседника».
  static const invitationQrDataField = Key('invitation_qr_data_field');

  /// Кнопка «Отправить знакомство» (принятие знакомства по payload).
  static const invitationSendAcquaintanceButton =
      Key('invitation_send_acquaintance_button');

  /// «Обновить» входящие приглашения.
  static const invitationRefreshButton = Key('invitation_refresh_button');

  /// «Принять» входящее приглашение (знакомство или вход в домен).
  static const invitationAcceptButton = Key('invitation_accept_button');

  /// Строка честного исхода отправки знакомства (P0-8): сценарий партнёра
  /// ретраит отправку, пока исход не станет успешным (хранилища создаются
  /// в фоне после входа - ранняя отправка молча не доезжает до remote).
  static const invitationSendOutcomeRow = Key('invitation_send_outcome_row');
}
