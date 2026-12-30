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

  // -- Доска/Сводка ----------------------------------------------------------
  // Плитки «Сводки» имеют собственные ключи main (HomePage.emptyGroupsKey /
  // groupKey(domainId) / taskListsKey / headerKey / moreMenuKey), выход —
  // UserProfilePage.signOutKey; сценарий patrol пользуется ими напрямую.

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
  /// Пункт меню «Подключить к хранилищу…» на странице содержимого домена.
  static const domainConnectStorageMenu = Key(
    'kinnee_domain_connect_storage_menu',
  );

  /// Поле «Данные QR-кода хранилища» в листе подключения (шаг 11).
  static const storageConnectPayloadField = Key(
    'kinnee_storage_connect_payload_field',
  );

  /// Кнопка «Дальше» (разобрать payload) в листе подключения.
  static const storageConnectParseButton = Key(
    'kinnee_storage_connect_parse_button',
  );

  /// Кнопка «Подключиться» в подтверждении листа подключения.
  static const storageConnectConfirmButton = Key(
    'kinnee_storage_connect_confirm_button',
  );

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

  /// Чип кандидата в исполнители в шторке деталей задачи (у «я» подпись —
  /// локализованная «Мне», поэтому ключ по id пользователя).
  static Key taskExecutorChip(String userId) =>
      Key('kinnee_task_executor_chip_$userId');

  /// Контейнер пульс-подсветки тайла задачи из тапа по уведомлению (шаг 36).
  static const taskTileHighlight = Key('kinnee_task_tile_highlight');

  // -- Таймлайн ---------------------------------------------------------------
  /// Вкладка «Таймлайн» в нижнем баре каркаса.
  static Key navTab(String tabId) => Key('kinnee_nav_tab_$tabId');

  /// Вкладка «Лично» в доке таймлайна.
  static const timelinePersonalTab = Key('kinnee_timeline_personal_tab');

  /// Вкладка домена в доке таймлайна.
  static Key timelineDomainTab(String domainId) =>
      Key('kinnee_timeline_domain_tab_$domainId');

  /// Колонка-нить участника в виде домена. Пилюли рисует канва (CustomPaint),
  /// поэтому ключ стоит на колонке: тест находит пейнтер нити и читает
  /// его капсулы. Индекс в ключе страхует от дубля id участника в домене
  /// (legacy): дубль ключа среди siblings ронял бы групповой вид; тест
  /// находит колонку предикатом [isTimelineThreadOf].
  static Key timelineThread(String userId, int index) =>
      Key('kinnee_timeline_thread_${userId}_$index');

  /// Ключ - колонка-нить участника [userId] ([timelineThread]).
  static bool isTimelineThreadOf(Key? key, String userId) =>
      key is ValueKey<String> &&
      key.value.startsWith('kinnee_timeline_thread_${userId}_');

  // -- Вход (шаг 52) ----------------------------------------------------------
  /// «Попробовать» (временный пользователь) на экране входа.
  static const loginBlankUserButton = Key('kinnee_login_blank_user_button');

  /// Переключатель «слить данные прежнего пользователя» на экране входа
  /// существующего пользователя.
  static const loginExistingMergeSwitch =
      Key('kinnee_login_existing_merge_switch');

  // -- Профиль ----------------------------------------------------------------
  /// Подтверждение выхода в диалоге «Выйти» (шаг 32-PR2: выход из профиля).
  static const signOutConfirmButton = Key('kinnee_sign_out_confirm_button');

  // -- Каркас (вкладки) и списки задач ---------------------------------------
  // Вкладки каркаса — UiKeys.navTab('timeline'/'dashboard') (см. «Таймлайн»).

  /// Карточка списка задач на странице «Списки задач» (личные списки —
  /// сценарий #195: личное дело B для копии «Занят»). У свежего пользователя
  /// список один — ключ не индексируется.
  static const taskListsCard = Key('kinnee_task_lists_card');

  // -- Захват мысли (шаг 16) ---------------------------------------------------
  /// «Ядро» — центральный слот бара (кнопка-действие, не вкладка):
  /// UiKeys.navTab('capture'). Оверлей поверх каркаса.
  static const captureOverlay = Key('kinnee_capture_overlay');

  /// Лента поставленных маркеров в оверлее.
  static const captureMarkerStrip = Key('kinnee_capture_marker_strip');

  /// Карточка результата («Мысль сохранена»).
  static const captureResult = Key('kinnee_capture_result');

  /// Поле текстового листа и кнопка «Сохранить».
  static const captureTextField = Key('kinnee_capture_text_field');
  static const captureSubmit = Key('kinnee_capture_submit');

  // -- Мастерская (шаг 16) -----------------------------------------------------
  /// Список «Мастерской».
  static const workshopList = Key('kinnee_workshop_list');

  /// Карточка мысли, плеер, «В архив», «Удалить» — по id мысли.
  static Key workshopTile(String thoughtId) =>
      Key('kinnee_workshop_tile_$thoughtId');
  static Key workshopTilePlay(String thoughtId) =>
      Key('kinnee_workshop_tile_play_$thoughtId');
  static Key workshopTileArchive(String thoughtId) =>
      Key('kinnee_workshop_tile_archive_$thoughtId');
  static Key workshopTileDelete(String thoughtId) =>
      Key('kinnee_workshop_tile_delete_$thoughtId');

  /// Карточка «Неразобранные мысли · N» на странице домена.
  static const thoughtInboxCard = Key('kinnee_thought_inbox_card');

  // -- Mesh (обмен по локальной сети, шаг 51 PR 3) -----------------------------
  /// Плитка настроек, ведущая на страницу mesh.
  static const meshSettingsTile = Key('kinnee_mesh_settings_tile');

  /// Переключатель «Обмен по локальной сети».
  static const meshEnabledSwitch = Key('kinnee_mesh_enabled_switch');

  /// Кнопка «Показать мой код» (QR-оффер сопряжения, D6).
  static const meshShowQrButton = Key('kinnee_mesh_show_qr_button');

  /// Кнопка «Сканировать код» (сканер payload оффера).
  static const meshScanQrButton = Key('kinnee_mesh_scan_qr_button');

  /// Поле ручного ввода payload оффера (без камеры — тесты и desktop).
  static const meshPayloadField = Key('kinnee_mesh_payload_field');

  /// Кнопка «Сопрячь» по введённому payload.
  static const meshConnectButton = Key('kinnee_mesh_connect_button');

  /// Кнопка «Подтвердить» в диалоге входящего запроса сопряжения.
  static const meshApprovePairingButton =
      Key('kinnee_mesh_approve_pairing_button');

  /// Кнопка «Отклонить» в диалоге входящего запроса сопряжения.
  static const meshRejectPairingButton =
      Key('kinnee_mesh_reject_pairing_button');

  /// Строка пира в списке сопряжённых устройств.
  static Key meshPeerRow(String deviceId) =>
      Key('kinnee_mesh_peer_row_$deviceId');

  /// Кнопка «Забыть» у строки пира.
  static Key meshUnpairButton(String deviceId) =>
      Key('kinnee_mesh_unpair_$deviceId');

  /// Строка health маяка в настройках mesh (sendHealthy/lastSendError).
  static const meshBeaconHealthRow = Key('kinnee_mesh_beacon_health_row');
}
