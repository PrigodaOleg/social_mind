// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get applicationTitle => 'Близкие';

  @override
  String get navTabTimeline => 'Расписание';

  @override
  String get navTabDashboard => 'Сводка';

  @override
  String get navTabMore => 'Ещё';

  @override
  String get userProfilePageName => 'Профиль пользователя';

  @override
  String get taskListPageName => 'Дела';

  @override
  String get taskListsPageName => 'Списки задач';

  @override
  String get taskListSyncPendingHint =>
      'Списка пока нет на устройстве — задача подтянется при синхронизации';

  @override
  String get taskListDefaultName => 'Новый список задач';

  @override
  String get domainListPageName => 'Группы';

  @override
  String get dashboardAllGroups => 'Все группы';

  @override
  String get dashboardEmptyGroups =>
      'Групп пока нет — познакомьтесь по QR-коду';

  @override
  String get dashboardMoreMenu => 'Ещё';

  @override
  String get dashboardKpiTitle => 'Что происходит';

  @override
  String get dashboardTodayTitle => 'Сегодня';

  @override
  String get dashboardTodayEmpty => 'На сегодня всё чисто';

  @override
  String get dashboardOverdueTitle => 'Просрочено';

  @override
  String get dashboardIncomingTitle => 'Входящие';

  @override
  String get dashboardBacklogTitle => 'Необработанные';

  @override
  String get menuNotificationRules => 'Правила уведомлений';

  @override
  String get signOutAction => 'Выйти';

  @override
  String get signOutConfirmTitle => 'Выйти?';

  @override
  String get signOutConfirmBody =>
      'Для повторного входа понадобятся ID и секрет.';

  @override
  String get domainListEmpty =>
      'Пока никого. Нажмите +, чтобы добавить близких';

  @override
  String get renameDomain => 'Переименовать';

  @override
  String get newDomainDialogTitle => 'Новая группа';

  @override
  String get domainName => 'Название';

  @override
  String get domainNameRequired => 'Введите название';

  @override
  String get domainMembersTitle => 'Участники';

  @override
  String get domainMemberYou => 'Вы';

  @override
  String get domainMemberUnknown => '…';

  @override
  String get taskListsEmpty =>
      'Списков задач пока нет. Нажмите +, чтобы создать';

  @override
  String get addTaskHint => 'Добавить задачу';

  @override
  String get loginHelloLabel => 'Привет, дорогой друг!';

  @override
  String get loginActionLabel => 'Войти как:';

  @override
  String get loginPutIdHintText => 'Введите ID для входа';

  @override
  String get loginExistingUserButtonText => 'Существующий пользователь';

  @override
  String get loginHomeStorageLabel => 'Домашнее хранилище';

  @override
  String get loginHomeStorageHint => 'Здесь будут храниться ваши данные';

  @override
  String get loginErrorInvalidCredentials =>
      'Неверный ID или секрет — проверьте данные и хранилище';

  @override
  String get loginErrorStorageUnavailable =>
      'Хранилище недоступно — проверьте сеть и попробуйте снова';

  @override
  String get loginErrorStorageNotConfigured =>
      'Хранилище не настроено в этой сборке';

  @override
  String get loginStorageNameFirebase => 'Firebase';

  @override
  String get loginStorageNameAppwrite => 'Appwrite';

  @override
  String get loginStorageNameSupabase => 'Supabase';

  @override
  String get loginStorageNotOffered =>
      'пока не включено — после строгих правил и проверки доступности из РФ';

  @override
  String get loginStorageNoPushes => 'без push-уведомлений';

  @override
  String get loginExistingUserActionLabel => 'Введите ваш ID';

  @override
  String get loginNewUserButtonText => 'Новый пользователь';

  @override
  String get loginBlankUserButtonText => 'Попробовать';

  @override
  String get loginMergeDataLabel => 'Слить данные прежнего пользователя';

  @override
  String get loginMergeDataHint =>
      'Домены и списки задач временного пользователя переедут в эту учётку';

  @override
  String get loginStorageModalTooltip => 'Настройки хранилищ';

  @override
  String get loginStorageModalTitle => 'Хранилища';

  @override
  String get loginStorageModalHint =>
      'Применится к пользователю, которого вы создадите или в которого войдёте';

  @override
  String get loginStorageUsedLabel => 'Используемые хранилища';

  @override
  String get loginStorageConnectionLabel => 'Данные подключения';

  @override
  String get loginStorageInstanceLabel => 'Проект / инстанс';

  @override
  String get loginStorageKeyLabel => 'Ключ доступа (anon key)';

  @override
  String get loginStorageModalDone => 'Готово';

  @override
  String get profileConvertAction => 'Сделать постоянным пользователем';

  @override
  String get profileConvertHint =>
      'Данные останутся. Учётка будет создана в домашнем хранилище с этими учётными данными.';

  @override
  String get profileConvertNameLabel => 'Имя';

  @override
  String get profileConvertSecretLabel => 'Секрет';

  @override
  String get profileConvertDone => 'Пользователь теперь постоянный';

  @override
  String get loginSaveCredentialsTitle => 'Сохранить ID пользователя?';

  @override
  String saveCredentialsUserValue(String name) {
    return 'пользователь: $name';
  }

  @override
  String saveCredentialsDateCreated(DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return 'создан: $dateString';
  }

  @override
  String saveCredentialsShareText(String name, DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return 'Данные пользователя Kinnee:\nимя пользователя: $name\nсоздан: $dateString';
  }

  @override
  String get unknownPageText => 'Запрошенная страница не существует';

  @override
  String get unknownPageTitle => 'Неизвестная страница';

  @override
  String get contactListPageName => 'Контакты';

  @override
  String get contactListEmpty => 'Контактов пока нет';

  @override
  String get contactListAdd => 'Добавить контакт';

  @override
  String get contactListDelete => 'Удалить';

  @override
  String contactListDeleteConfirm(Object name) {
    return 'Удалить контакт \"$name\"?';
  }

  @override
  String get contactListAliasLabel => 'Псевдоним';

  @override
  String get contactListCopyId => 'Копировать ID';

  @override
  String get contactListCopied => 'Скопировано';

  @override
  String get contactPickerTitle => 'Выберите контакты';

  @override
  String get taskListViewAll => 'Все задачи';

  @override
  String get taskListViewActiveOnly => 'Активные задачи';

  @override
  String get taskListViewActiveFirst => 'Сначала активные';

  @override
  String get taskListViewDueTime => 'По сроку';

  @override
  String get changeTaskListViewMode => 'Изменить вид';

  @override
  String get editTaskListSettings => 'Настройки списка задач';

  @override
  String get newTaskList => 'Новый список задач';

  @override
  String get taskListNameRequired => 'Введите название';

  @override
  String get taskListName => 'Название';

  @override
  String get cancel => 'Отмена';

  @override
  String get create => 'Создать';

  @override
  String get save => 'Сохранить';

  @override
  String get addTaskList => 'Добавить список задач';

  @override
  String get tasksListsTitle => 'Списки задач';

  @override
  String get taskListOpenDetails => 'Детали задачи';

  @override
  String get taskDetailsExecutor => 'Исполнитель';

  @override
  String get taskDetailsMe => 'Я';

  @override
  String get taskDetailsAssign => 'Назначить';

  @override
  String get taskTileYou => 'Вы';

  @override
  String get taskDetailsDeadline => 'Дедлайн';

  @override
  String get taskDetailsSetDeadline => 'Назначить дедлайн';

  @override
  String get taskDetailsTime => 'Время';

  @override
  String get taskDetailsSetTime => 'Поставить на время';

  @override
  String get taskDetailsChangeTime => 'Изменить';

  @override
  String get taskDetailsDuration30m => '30 мин';

  @override
  String get taskDetailsDuration1h => '1 ч';

  @override
  String get taskDetailsDuration2h => '2 ч';

  @override
  String get userProjectionDescription =>
      'Проекция пользователя - это не настоящий пользователь, а некоторая сущность, которая выполняет роль пользователя. Технически с ней можно делать все то же самое, что с пользователем: назначать задачи, приглашать в группы... Однако реальный человек связан со своей проекцией только косвенно. Если существует канал связи с реальным человеком, то по нему можно попытаться доставить контекст проекции. Реальный человек существует как пользователь в базе, то контекст проекции можно передать ему непосредственно.';

  @override
  String get invitationsPageTitle => 'Приглашения и знакомства';

  @override
  String get invitationsAcquaintanceTitle => 'Знакомство';

  @override
  String get invitationsAcquaintanceHint =>
      'Покажите этот QR-код при личной встрече. Собеседник отсканирует его и отправит вам ответное приглашение.';

  @override
  String get invitationsShowMyQr => 'Показать мой QR';

  @override
  String get invitationsSendByQrTitle => 'Отправить знакомство по чужому QR';

  @override
  String get invitationsQrDataLabel => 'Данные QR-кода собеседника';

  @override
  String get invitationsSendAcquaintance => 'Отправить знакомство';

  @override
  String get invitationsIncomingTitle => 'Входящие знакомства';

  @override
  String get invitationsRefresh => 'Обновить';

  @override
  String get invitationsAccept => 'Принять';

  @override
  String get invitationsDecline => 'Отклонить';

  @override
  String get invitationsOutgoingTitle => 'Исходящие приглашения';

  @override
  String get invitationsOutgoingEmpty => 'Нет исходящих приглашений';

  @override
  String get invitationsStatusPending => 'Ожидает ответа';

  @override
  String get invitationsStatusApproved => 'Одобрено';

  @override
  String get invitationsStatusDeclined => 'Отклонено';

  @override
  String get invitationsStatusAccepted => 'Принято';

  @override
  String get invitationsStatusCanceled => 'Отменено';

  @override
  String get invitationsSentOk => 'Отправлено';

  @override
  String get invitationsSendFailedOffline =>
      'Не отправлено: нет сети. Повторите попытку';

  @override
  String get invitationsSendFailed => 'Не отправлено. Повторите попытку';

  @override
  String get invitationsErrorInvalidQr => 'Некорректные данные QR-кода';

  @override
  String get invitationsErrorNotFound => 'Приглашение не найдено';

  @override
  String get invitationsErrorOffline => 'Нет сети. Повторите попытку';

  @override
  String get invitationsErrorGeneric =>
      'Что-то пошло не так. Повторите попытку';

  @override
  String get invitationsIncomingLoadFailed =>
      'Не удалось загрузить входящие. Повторите попытку';

  @override
  String get invitationsUnknownSender => 'Без имени';

  @override
  String get invitationsNoIncoming => 'Нет входящих приглашений';

  @override
  String invitationsDomainCreated(int count) {
    return 'Домен создан: $count участников';
  }

  @override
  String get invitationsIncomingDomainJoinTitle => 'Вход в общий домен';

  @override
  String invitationsIncomingDomainJoinBody(Object name) {
    return 'Это не новое знакомство: $name приглашает вас в общий домен. Если примете, он появится среди ваших доменов.';
  }

  @override
  String get invitationsIncomingDomainJoinBodyWithoutName =>
      'Это не новое знакомство: вас приглашают в общий домен. Если примете, он появится среди ваших доменов.';

  @override
  String get invitationsScanQr => 'Сканировать QR';

  @override
  String get qrScannerTitle => 'Сканирование QR-кода';

  @override
  String get qrScannerHint => 'Наведите камеру на QR-код';

  @override
  String get qrScannerPermissionDenied =>
      'Доступ к камере запрещён. Разрешите камеру в настройках системы и повторите попытку.';

  @override
  String get qrNotRecognized => 'QR-код не распознан';

  @override
  String get invitationsConfirmAcquaintanceTitle => 'Добавить знакомство?';

  @override
  String invitationsConfirmAcquaintanceBody(Object name) {
    return 'Отправить приглашение на знакомство $name?';
  }

  @override
  String get invitationsConfirmDomainJoinTitle => 'Вход в общую группу?';

  @override
  String get invitationsConfirmDomainJoinBody =>
      'Это не новое знакомство: так передают приглашение войти в общую группу.';

  @override
  String get domainInviteAction => 'Пригласить в группу';

  @override
  String get domainConnectStorageAction => 'Подключить к хранилищу…';

  @override
  String get storageConnectSheetTitle => 'Подключить домен к хранилищу';

  @override
  String get storageConnectPayloadLabel => 'Данные QR-кода хранилища';

  @override
  String get storageConnectContinue => 'Дальше';

  @override
  String get storageConnectConfirmTitle => 'Подключиться к хранилищу?';

  @override
  String storageConnectOfferedBy(Object name) {
    return 'Хранилище предлагает $name';
  }

  @override
  String storageConnectStorageAddress(Object address) {
    return 'Хранилище: $address';
  }

  @override
  String storageConnectWhatMoves(Object domain) {
    return 'Правки домена «$domain» переедут в это хранилище вместе с его задачами. Личные данные и другие домены останутся в вашем домашнем хранилище. Участники домена смогут работать в нём, подключившись к этому хранилищу по той же ссылке.';
  }

  @override
  String get storageConnectConnect => 'Подключиться';

  @override
  String get storageConnectSecretTitle => 'Введите ваш секрет';

  @override
  String get storageConnectSecretLabel => 'Секрет';

  @override
  String get storageConnectSecretHint =>
      'Секрет не сохраняется на устройстве — он нужен, чтобы создать вашу учётную запись в предлагаемом хранилище.';

  @override
  String get storageConnectSuccess => 'Домен переезжает в новое хранилище';

  @override
  String get storageConnectFailed => 'Не удалось подключить хранилище';

  @override
  String get domainInvitationsTitle => 'Приглашения';

  @override
  String domainInviteProposal(Object invitee, Object inviter) {
    return '$inviter приглашает $invitee';
  }

  @override
  String get domainInviteApprove => 'Согласен';

  @override
  String get domainInviteReject => 'Не согласен';

  @override
  String get domainInviteWithdraw => 'Отозвать';

  @override
  String get domainInviteSent => 'Приглашение отправлено';

  @override
  String domainInviteCard(Object domain) {
    return 'Приглашение в группу «$domain»';
  }

  @override
  String domainInviteFrom(Object name) {
    return 'от $name';
  }

  @override
  String get domainInviteNoCandidates =>
      'Приглашать некого — сначала добавьте знакомых';

  @override
  String get confirm => 'Подтвердить';

  @override
  String get notificationsPageTitle => 'Уведомления';

  @override
  String get notificationsRulesTitle => 'Правила уведомлений';

  @override
  String get notificationsRulesHint =>
      'Определите, о каких событиях и от кого вы хотите получать уведомления.';

  @override
  String get notificationsAddRule => 'Добавить правило (задачи и приглашения)';

  @override
  String get notificationsPublishRules =>
      'Выгрузить правила на сервер (для офлайн-пушей)';

  @override
  String get notificationsRecentTitle => 'Последние уведомления';

  @override
  String get notificationsEmpty => 'Пока нет уведомлений';

  @override
  String get notificationsEventTaskAssigned => 'Назначение задачи';

  @override
  String get notificationsEventTaskCompleted => 'Задача завершена';

  @override
  String get notificationsEventInvitation => 'Приглашение';

  @override
  String get notificationsFromAll => 'все события';

  @override
  String get notificationsActorsFrom => 'от всех';

  @override
  String notificationsActorsCount(int count) {
    return 'от $count польз.';
  }

  @override
  String get notificationsAllDomains => 'все группы';

  @override
  String notificationsDomainsCount(int count) {
    return '$count групп';
  }

  @override
  String notificationsFrom(String actor) {
    return 'от $actor';
  }

  @override
  String get lifeTimelineModePersonal => 'Лично';

  @override
  String get lifeTimelineModeGroup => 'Группа';

  @override
  String get lifeTimelineHints => 'Подсказки контекста';

  @override
  String get lifeTimelineParticipants => 'Участники';

  @override
  String get lifeTimelineNoHints => 'Движок не нашёл подсказок';

  @override
  String get lifeTimelineEnergy => 'Энергия';

  @override
  String get lifeTimelineMood => 'Настроение';

  @override
  String get notificationsChannelName => 'События';

  @override
  String get notificationsOpenAction => 'Открыть';

  @override
  String pushTaskAssignedBody(String actor) {
    return '$actor: назначена задача';
  }

  @override
  String get pushTaskAssignedNoActor => 'Вам назначена задача';

  @override
  String pushTaskCompletedBody(String actor) {
    return '$actor: задача выполнена';
  }

  @override
  String get pushTaskCompletedNoActor => 'Задача выполнена';

  @override
  String pushTaskUncompletedBody(String actor) {
    return '$actor: задача снова в работе';
  }

  @override
  String get pushTaskUncompletedNoActor => 'Задача снова в работе';

  @override
  String get syncBlockedAuthTitle => 'Изменения не синхронизируются';

  @override
  String get syncBlockedAuthBody =>
      'Сохранены только на этом устройстве: не удалось войти в удалённое хранилище. Выйдите и войдите снова с верным секретом.';

  @override
  String get syncBlockedSchemaBody =>
      'Хранилище обновлено новой версией приложения. Обновите приложение — изменения сохранены на устройстве и уйдут после обновления.';

  @override
  String get syncBlockedDismiss => 'Скрыть';

  @override
  String get syncActivitySyncing => 'Синхронизация…';

  @override
  String get syncActivityOffline =>
      'Нет сети — изменения сохранены на устройстве';

  @override
  String get syncActivityDeferred => 'Синхронизация отложена';

  @override
  String get syncActivityError => 'Ошибка синхронизации';

  @override
  String get taskNotConfirmedTooltip => 'Правка ещё не подтверждена сервером';

  @override
  String get acquaintanceQrFillProfile =>
      'Заполните имя в профиле, чтобы показать QR-код знакомства';

  @override
  String get settingsPageName => 'Настройки';

  @override
  String get settingsSectionTheme => 'Тема';

  @override
  String get themeLight => 'Светлая';

  @override
  String get themeDark => 'Тёмная';

  @override
  String get themeSystem => 'Системная';

  @override
  String get settingsSectionLanguage => 'Язык';

  @override
  String get languageSystem => 'Системный';

  @override
  String get languageRussian => 'Русский';

  @override
  String get languageEnglish => 'English';

  @override
  String get settingsSectionStorages => 'Удалённые хранилища';

  @override
  String get settingsStoragesEmpty =>
      'Пока нет подключённых хранилищ — подключаются при входе';

  @override
  String get settingsStorageDisabled => 'отключено';

  @override
  String get settingsSectionAbout => 'О приложении';

  @override
  String get settingsAboutApp => 'Приложение';

  @override
  String get settingsAboutVersion => 'Версия';

  @override
  String get settingsAboutBuild => 'Сборка';

  @override
  String get captureCoreLabel => 'Записать мысль';

  @override
  String get captureHoldHint => 'Зажмите, чтобы наговорить';

  @override
  String get textCaptureTitle => 'Записать мысль';

  @override
  String get textCaptureHint => 'Мысль…';

  @override
  String get textCaptureSave => 'Сохранить';

  @override
  String get captureMarkerBranch => 'Ветка';

  @override
  String get captureMarkerImportant => 'Важно';

  @override
  String get captureMarkerQuestion => 'Вопрос';

  @override
  String get captureRecordingStarted => 'Запись началась';

  @override
  String captureSavedAnnouncement(String time) {
    return 'Мысль сохранена, $time';
  }

  @override
  String get captureSavedTitle => 'Мысль сохранена';

  @override
  String captureMarkersCount(int count) {
    return '$count маркеров';
  }

  @override
  String get captureOpenWorkshop => 'Открыть Мастерскую';

  @override
  String get captureErrorMicDenied => 'Нужен доступ к микрофону';

  @override
  String get captureErrorMicStart => 'Не удалось начать запись';

  @override
  String get captureErrorRecording => 'Запись не удалась';

  @override
  String get navTabWorkshop => 'Мастерская';

  @override
  String get workshopTitle => 'Мастерская';

  @override
  String get workshopEmpty =>
      'Мыслей пока нет — зажмите кнопку в центре нижней панели';

  @override
  String get workshopInboxSection => 'Неразобранные';

  @override
  String get workshopArchiveSection => 'Архив';

  @override
  String workshopInboxCard(int count) {
    return 'Неразобранные мысли · $count';
  }

  @override
  String workshopAudioBudget(int count, String size) {
    return 'Аудио: $count файлов · $size';
  }

  @override
  String get workshopPlaying => 'Играет';

  @override
  String get workshopPlayA11y => 'Воспроизвести';

  @override
  String get workshopSourceUnavailable =>
      'Исходник недоступен: на web аудио хранится до перезагрузки вкладки';

  @override
  String get workshopArchiveAction => 'В архив';

  @override
  String get workshopUnarchiveAction => 'Вернуть';

  @override
  String get workshopDeleteAction => 'Удалить';

  @override
  String get thoughtStatusRecording => 'Записывается';

  @override
  String get thoughtStatusWaiting => 'Ждёт расшифровки';

  @override
  String get thoughtStatusTranscribed => 'Расшифровано';

  @override
  String get thoughtStatusClassified => 'Готово к решению';

  @override
  String get thoughtStatusScheduled => 'Запланировано';

  @override
  String get thoughtStatusArchived => 'В архиве';

  @override
  String get thoughtStatusFailed => 'Не записалось';

  @override
  String get thoughtEndReasonCall => 'Прервано звонком';

  @override
  String get thoughtEndReasonBackground => 'Прервано сворачиванием';

  @override
  String get thoughtEndReasonCrash => 'Прервано сбоем';

  @override
  String get thoughtEndReasonLimit => 'Достигнут лимит записи';

  @override
  String get thoughtEndReasonError => 'Ошибка записи';

  @override
  String get thoughtEndReasonLost => 'Исходник потерян';

  @override
  String get personalDomainTitle => 'Личное';

  @override
  String workshopSizeKb(int n) {
    return '$n КБ';
  }

  @override
  String workshopSizeMb(String n) {
    return '$n МБ';
  }

  @override
  String get settingsSectionMesh => 'Локальная сеть';

  @override
  String get settingsMeshOpen => 'Устройства и сопряжение';

  @override
  String get meshPageTitle => 'Обмен по локальной сети';

  @override
  String get meshEnabledLabel => 'Обмен по локальной сети';

  @override
  String get meshEnabledHint =>
      'Передаёт изменения напрямую между сопряжёнными вашими устройствами в одной Wi‑Fi сети. Облако по-прежнему хранит всё как раньше.';

  @override
  String get meshDeviceLabel => 'Это устройство';

  @override
  String get meshBeaconHealthy => 'Маяк: работает';

  @override
  String get meshBeaconSendError =>
      'Маяк: сеть блокирует обнаружение — сопряжение по QR-коду работает';

  @override
  String get meshPairingSection => 'Сопряжение устройства';

  @override
  String get meshPairingHint =>
      'Покажите код этого устройства и отсканируйте его вторым устройством или вставьте код другого устройства ниже.';

  @override
  String get meshShowQr => 'Показать мой код';

  @override
  String get meshScanQr => 'Сканировать код';

  @override
  String get meshPayloadHint => 'Код с другого устройства';

  @override
  String get meshConnectButton => 'Сопрячь';

  @override
  String get meshQrDialogTitle => 'Код сопряжения';

  @override
  String get meshQrDialogHint => 'Отсканируйте этот код на другом устройстве.';

  @override
  String get meshQrDialogUnavailable =>
      'Mesh выключен — включите обмен, чтобы показать код';

  @override
  String get meshPairingWaiting =>
      'Ожидаем подтверждение на другом устройстве…';

  @override
  String meshPairingSuccess(String name) {
    return 'Сопряжено с $name';
  }

  @override
  String get meshPairingFailed => 'Сопряжение не удалось';

  @override
  String get meshIncomingTitle => 'Запрос сопряжения';

  @override
  String meshIncomingText(String name) {
    return 'Устройство «$name» хочет сопрячься с этим по локальной сети.';
  }

  @override
  String get meshApprove => 'Подтвердить';

  @override
  String get meshReject => 'Отклонить';

  @override
  String get meshPeersSection => 'Сопряжённые устройства';

  @override
  String get meshNoPeers => 'Пока нет сопряжённых устройств';

  @override
  String get meshPeerConnected => 'на связи';

  @override
  String get meshPeerOffline => 'не в сети';

  @override
  String get meshUnpair => 'Забыть';

  @override
  String get meshUnpairConfirmTitle => 'Забыть устройство?';

  @override
  String meshUnpairConfirmText(String name) {
    return 'Устройство $name больше не будет получать изменения с этого. Отключите его и на другом устройстве.';
  }
}
