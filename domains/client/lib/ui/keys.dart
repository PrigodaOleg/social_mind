import 'package:flutter/material.dart';

/// Ключи виджетов для Patrol-тестов (patrol_test/) и smoke-проверок UI.
///
/// Один источник имён для кода и тестов (решение шага 38, D5): Patrol-тесты
/// ищут виджеты только по ключам отсюда — текст и координаты не используются,
/// потому что ломаются от локали и раскладки. Значения с префиксом `kinnee_`,
/// чтобы не пересекаться со случайными ключами.
///
/// Добавлять ключ только под реальный тестовый сценарий и только вместе с
/// ним; ключи без теста не держим.
class UiKeys {
  UiKeys._();

  // -- Логин ----------------------------------------------------------------
  /// Кнопка «Новый пользователь» (CreateUserPage в шторке).
  static const loginNewUserButton = Key('kinnee_login_new_user_button');

  /// Кнопка «Существующий пользователь» (LoginUserExistingPage в шторке).
  static const loginExistingUserButton = Key(
    'kinnee_login_existing_user_button',
  );

  /// Поле имени на экране создания пользователя.
  static const createUserNameField = Key('kinnee_create_user_name_field');

  /// Поле секрета на экране создания пользователя.
  static const createUserSecretField = Key('kinnee_create_user_secret_field');

  /// Кнопка завершения создания пользователя.
  static const createUserFinishButton = Key(
    'kinnee_create_user_finish_button',
  );

  /// Кнопка «продолжить» на шторке сохранения учетных данных (стрелка).
  static const saveCredentialsContinueButton = Key(
    'kinnee_save_credentials_continue_button',
  );

  /// Поле ID на экране входа существующего пользователя.
  static const loginExistingIdField = Key('kinnee_login_existing_id_field');

  /// Поле секрета на экране входа существующего пользователя.
  static const loginExistingSecretField = Key(
    'kinnee_login_existing_secret_field',
  );

  /// Кнопка входа существующего пользователя.
  static const loginExistingSubmitButton = Key(
    'kinnee_login_existing_submit_button',
  );

  // -- Доска (home) ----------------------------------------------------------
  /// Плитка «Списки задач».
  static const homeTaskListsTile = Key('kinnee_home_task_lists_tile');

  /// Плитка «Домены».
  static const homeDomainsTile = Key('kinnee_home_domains_tile');

  /// Плитка «Знакомства».
  static const homeInvitationsTile = Key('kinnee_home_invitations_tile');

  /// Плитка «Выход».
  static const homeLogoutTile = Key('kinnee_home_logout_tile');

  // -- Знакомства ------------------------------------------------------------
  /// Кнопка «Показать мой QR».
  static const invitationsShowMyQrButton = Key(
    'kinnee_invitations_show_my_qr_button',
  );

  /// Поле «Данные QR-кода собеседника» (ввод payload руками).
  static const invitationsPayloadField = Key(
    'kinnee_invitations_payload_field',
  );

  /// Кнопка «Отправить знакомство».
  static const invitationsSendAcquaintanceButton = Key(
    'kinnee_invitations_send_acquaintance_button',
  );

  /// Кнопка «Обновить» (входящие приглашения).
  static const invitationsRefreshButton = Key(
    'kinnee_invitations_refresh_button',
  );

  /// Кнопка «Принять» на карточке входящего приглашения. В сценарии patrol
  /// pending-карточка одна — ключ не индексируется.
  static const invitationsAcceptButton = Key(
    'kinnee_invitations_accept_button',
  );

  // -- Домены и списки задач -------------------------------------------------
  /// Карточка домена в списке доменов (индексируется при нескольких).
  static const domainListCard = Key('kinnee_domain_list_card');

  /// Строка «Добавить список задач» на странице содержимого домена.
  static const domainAddTaskListTile = Key(
    'kinnee_domain_add_task_list_tile',
  );

  /// Поле имени нового списка задач (диалог).
  static const newTaskListNameField = Key('kinnee_new_task_list_name_field');

  /// Кнопка «Создать» в диалоге нового списка задач.
  static const newTaskListCreateButton = Key(
    'kinnee_new_task_list_create_button',
  );

  /// FAB «добавить задачу» на странице списка задач.
  static const taskListAddTaskFab = Key('kinnee_task_list_add_task_fab');

  /// Кнопка «детали задачи» на тайле (шторка с исполнителем).
  static const taskDetailsButton = Key('kinnee_task_details_button');

  /// Кнопка «Сохранить» в шторке деталей задачи.
  static const taskDetailsSaveButton = Key('kinnee_task_details_save_button');

  /// Контейнер пульс-подсветки тайла задачи из тапа по уведомлению (шаг 36).
  static const taskTileHighlight = Key('kinnee_task_tile_highlight');
}
