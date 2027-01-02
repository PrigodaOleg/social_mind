import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ru.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ru'),
  ];

  /// No description provided for @applicationTitle.
  ///
  /// In ru, this message translates to:
  /// **'Близкие'**
  String get applicationTitle;

  /// No description provided for @navTabTimeline.
  ///
  /// In ru, this message translates to:
  /// **'Расписание'**
  String get navTabTimeline;

  /// No description provided for @navTabDashboard.
  ///
  /// In ru, this message translates to:
  /// **'Сводка'**
  String get navTabDashboard;

  /// No description provided for @navTabMore.
  ///
  /// In ru, this message translates to:
  /// **'Ещё'**
  String get navTabMore;

  /// No description provided for @userProfilePageName.
  ///
  /// In ru, this message translates to:
  /// **'Профиль пользователя'**
  String get userProfilePageName;

  /// No description provided for @taskListPageName.
  ///
  /// In ru, this message translates to:
  /// **'Дела'**
  String get taskListPageName;

  /// No description provided for @taskListsPageName.
  ///
  /// In ru, this message translates to:
  /// **'Списки задач'**
  String get taskListsPageName;

  /// No description provided for @taskListSyncPendingHint.
  ///
  /// In ru, this message translates to:
  /// **'Списка пока нет на устройстве — задача подтянется при синхронизации'**
  String get taskListSyncPendingHint;

  /// No description provided for @taskListDefaultName.
  ///
  /// In ru, this message translates to:
  /// **'Новый список задач'**
  String get taskListDefaultName;

  /// No description provided for @domainListPageName.
  ///
  /// In ru, this message translates to:
  /// **'Группы'**
  String get domainListPageName;

  /// No description provided for @dashboardAllGroups.
  ///
  /// In ru, this message translates to:
  /// **'Все группы'**
  String get dashboardAllGroups;

  /// No description provided for @dashboardEmptyGroups.
  ///
  /// In ru, this message translates to:
  /// **'Групп пока нет — познакомьтесь по QR-коду'**
  String get dashboardEmptyGroups;

  /// No description provided for @dashboardMoreMenu.
  ///
  /// In ru, this message translates to:
  /// **'Ещё'**
  String get dashboardMoreMenu;

  /// No description provided for @dashboardKpiTitle.
  ///
  /// In ru, this message translates to:
  /// **'Что происходит'**
  String get dashboardKpiTitle;

  /// No description provided for @dashboardTodayTitle.
  ///
  /// In ru, this message translates to:
  /// **'Сегодня'**
  String get dashboardTodayTitle;

  /// No description provided for @dashboardTodayEmpty.
  ///
  /// In ru, this message translates to:
  /// **'На сегодня всё чисто'**
  String get dashboardTodayEmpty;

  /// No description provided for @dashboardOverdueTitle.
  ///
  /// In ru, this message translates to:
  /// **'Просрочено'**
  String get dashboardOverdueTitle;

  /// No description provided for @dashboardIncomingTitle.
  ///
  /// In ru, this message translates to:
  /// **'Входящие'**
  String get dashboardIncomingTitle;

  /// No description provided for @dashboardBacklogTitle.
  ///
  /// In ru, this message translates to:
  /// **'Необработанные'**
  String get dashboardBacklogTitle;

  /// No description provided for @menuNotificationRules.
  ///
  /// In ru, this message translates to:
  /// **'Правила уведомлений'**
  String get menuNotificationRules;

  /// No description provided for @signOutAction.
  ///
  /// In ru, this message translates to:
  /// **'Выйти'**
  String get signOutAction;

  /// No description provided for @signOutConfirmTitle.
  ///
  /// In ru, this message translates to:
  /// **'Выйти?'**
  String get signOutConfirmTitle;

  /// No description provided for @signOutConfirmBody.
  ///
  /// In ru, this message translates to:
  /// **'Для повторного входа понадобятся ID и секрет.'**
  String get signOutConfirmBody;

  /// No description provided for @domainListEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Пока никого. Нажмите +, чтобы добавить близких'**
  String get domainListEmpty;

  /// No description provided for @renameDomain.
  ///
  /// In ru, this message translates to:
  /// **'Переименовать'**
  String get renameDomain;

  /// No description provided for @newDomainDialogTitle.
  ///
  /// In ru, this message translates to:
  /// **'Новая группа'**
  String get newDomainDialogTitle;

  /// No description provided for @domainName.
  ///
  /// In ru, this message translates to:
  /// **'Название'**
  String get domainName;

  /// No description provided for @domainNameRequired.
  ///
  /// In ru, this message translates to:
  /// **'Введите название'**
  String get domainNameRequired;

  /// No description provided for @domainMembersTitle.
  ///
  /// In ru, this message translates to:
  /// **'Участники'**
  String get domainMembersTitle;

  /// No description provided for @domainMemberYou.
  ///
  /// In ru, this message translates to:
  /// **'Вы'**
  String get domainMemberYou;

  /// No description provided for @domainMemberUnknown.
  ///
  /// In ru, this message translates to:
  /// **'…'**
  String get domainMemberUnknown;

  /// No description provided for @taskListsEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Списков задач пока нет. Нажмите +, чтобы создать'**
  String get taskListsEmpty;

  /// No description provided for @addTaskHint.
  ///
  /// In ru, this message translates to:
  /// **'Добавить задачу'**
  String get addTaskHint;

  /// No description provided for @loginHelloLabel.
  ///
  /// In ru, this message translates to:
  /// **'Привет, дорогой друг!'**
  String get loginHelloLabel;

  /// No description provided for @loginActionLabel.
  ///
  /// In ru, this message translates to:
  /// **'Войти как:'**
  String get loginActionLabel;

  /// No description provided for @loginPutIdHintText.
  ///
  /// In ru, this message translates to:
  /// **'Введите ID для входа'**
  String get loginPutIdHintText;

  /// No description provided for @loginExistingUserButtonText.
  ///
  /// In ru, this message translates to:
  /// **'Существующий пользователь'**
  String get loginExistingUserButtonText;

  /// No description provided for @loginHomeStorageLabel.
  ///
  /// In ru, this message translates to:
  /// **'Домашнее хранилище'**
  String get loginHomeStorageLabel;

  /// No description provided for @loginHomeStorageHint.
  ///
  /// In ru, this message translates to:
  /// **'Здесь будут храниться ваши данные'**
  String get loginHomeStorageHint;

  /// No description provided for @loginErrorInvalidCredentials.
  ///
  /// In ru, this message translates to:
  /// **'Неверный ID или секрет — проверьте данные и хранилище'**
  String get loginErrorInvalidCredentials;

  /// No description provided for @loginErrorStorageUnavailable.
  ///
  /// In ru, this message translates to:
  /// **'Хранилище недоступно — проверьте сеть и попробуйте снова'**
  String get loginErrorStorageUnavailable;

  /// No description provided for @loginErrorStorageNotConfigured.
  ///
  /// In ru, this message translates to:
  /// **'Хранилище не настроено в этой сборке'**
  String get loginErrorStorageNotConfigured;

  /// No description provided for @loginStorageNameFirebase.
  ///
  /// In ru, this message translates to:
  /// **'Firebase'**
  String get loginStorageNameFirebase;

  /// No description provided for @loginStorageNameAppwrite.
  ///
  /// In ru, this message translates to:
  /// **'Appwrite'**
  String get loginStorageNameAppwrite;

  /// No description provided for @loginStorageNameSupabase.
  ///
  /// In ru, this message translates to:
  /// **'Supabase'**
  String get loginStorageNameSupabase;

  /// No description provided for @loginStorageNotOffered.
  ///
  /// In ru, this message translates to:
  /// **'пока не включено — после строгих правил и проверки доступности из РФ'**
  String get loginStorageNotOffered;

  /// No description provided for @loginStorageNoPushes.
  ///
  /// In ru, this message translates to:
  /// **'без push-уведомлений'**
  String get loginStorageNoPushes;

  /// No description provided for @loginExistingUserActionLabel.
  ///
  /// In ru, this message translates to:
  /// **'Введите ваш ID'**
  String get loginExistingUserActionLabel;

  /// No description provided for @loginNewUserButtonText.
  ///
  /// In ru, this message translates to:
  /// **'Новый пользователь'**
  String get loginNewUserButtonText;

  /// No description provided for @loginBlankUserButtonText.
  ///
  /// In ru, this message translates to:
  /// **'Попробовать'**
  String get loginBlankUserButtonText;

  /// No description provided for @loginMergeDataLabel.
  ///
  /// In ru, this message translates to:
  /// **'Слить данные прежнего пользователя'**
  String get loginMergeDataLabel;

  /// No description provided for @loginMergeDataHint.
  ///
  /// In ru, this message translates to:
  /// **'Домены и списки задач временного пользователя переедут в эту учётку'**
  String get loginMergeDataHint;

  /// No description provided for @loginStorageModalTooltip.
  ///
  /// In ru, this message translates to:
  /// **'Настройки хранилищ'**
  String get loginStorageModalTooltip;

  /// No description provided for @loginStorageModalTitle.
  ///
  /// In ru, this message translates to:
  /// **'Хранилища'**
  String get loginStorageModalTitle;

  /// No description provided for @loginStorageModalHint.
  ///
  /// In ru, this message translates to:
  /// **'Применится к пользователю, которого вы создадите или в которого войдёте'**
  String get loginStorageModalHint;

  /// No description provided for @loginStorageUsedLabel.
  ///
  /// In ru, this message translates to:
  /// **'Используемые хранилища'**
  String get loginStorageUsedLabel;

  /// No description provided for @loginStorageConnectionLabel.
  ///
  /// In ru, this message translates to:
  /// **'Данные подключения'**
  String get loginStorageConnectionLabel;

  /// No description provided for @loginStorageInstanceLabel.
  ///
  /// In ru, this message translates to:
  /// **'Проект / инстанс'**
  String get loginStorageInstanceLabel;

  /// No description provided for @loginStorageKeyLabel.
  ///
  /// In ru, this message translates to:
  /// **'Ключ доступа (anon key)'**
  String get loginStorageKeyLabel;

  /// No description provided for @loginStorageModalDone.
  ///
  /// In ru, this message translates to:
  /// **'Готово'**
  String get loginStorageModalDone;

  /// No description provided for @profileConvertAction.
  ///
  /// In ru, this message translates to:
  /// **'Сделать постоянным пользователем'**
  String get profileConvertAction;

  /// No description provided for @profileConvertHint.
  ///
  /// In ru, this message translates to:
  /// **'Данные останутся. Учётка будет создана в домашнем хранилище с этими учётными данными.'**
  String get profileConvertHint;

  /// No description provided for @profileConvertNameLabel.
  ///
  /// In ru, this message translates to:
  /// **'Имя'**
  String get profileConvertNameLabel;

  /// No description provided for @profileConvertSecretLabel.
  ///
  /// In ru, this message translates to:
  /// **'Секрет'**
  String get profileConvertSecretLabel;

  /// No description provided for @profileConvertDone.
  ///
  /// In ru, this message translates to:
  /// **'Пользователь теперь постоянный'**
  String get profileConvertDone;

  /// No description provided for @loginSaveCredentialsTitle.
  ///
  /// In ru, this message translates to:
  /// **'Сохранить ID пользователя?'**
  String get loginSaveCredentialsTitle;

  /// No description provided for @saveCredentialsUserValue.
  ///
  /// In ru, this message translates to:
  /// **'пользователь: {name}'**
  String saveCredentialsUserValue(String name);

  /// No description provided for @saveCredentialsDateCreated.
  ///
  /// In ru, this message translates to:
  /// **'создан: {date}'**
  String saveCredentialsDateCreated(DateTime date);

  /// No description provided for @saveCredentialsShareText.
  ///
  /// In ru, this message translates to:
  /// **'Данные пользователя Kinnee:\nимя пользователя: {name}\nсоздан: {date}'**
  String saveCredentialsShareText(String name, DateTime date);

  /// No description provided for @unknownPageText.
  ///
  /// In ru, this message translates to:
  /// **'Запрошенная страница не существует'**
  String get unknownPageText;

  /// No description provided for @unknownPageTitle.
  ///
  /// In ru, this message translates to:
  /// **'Неизвестная страница'**
  String get unknownPageTitle;

  /// No description provided for @contactListPageName.
  ///
  /// In ru, this message translates to:
  /// **'Контакты'**
  String get contactListPageName;

  /// No description provided for @contactListEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Контактов пока нет'**
  String get contactListEmpty;

  /// No description provided for @contactListAdd.
  ///
  /// In ru, this message translates to:
  /// **'Добавить контакт'**
  String get contactListAdd;

  /// No description provided for @contactListDelete.
  ///
  /// In ru, this message translates to:
  /// **'Удалить'**
  String get contactListDelete;

  /// No description provided for @contactListDeleteConfirm.
  ///
  /// In ru, this message translates to:
  /// **'Удалить контакт \"{name}\"?'**
  String contactListDeleteConfirm(Object name);

  /// No description provided for @contactListAliasLabel.
  ///
  /// In ru, this message translates to:
  /// **'Псевдоним'**
  String get contactListAliasLabel;

  /// No description provided for @contactListCopyId.
  ///
  /// In ru, this message translates to:
  /// **'Копировать ID'**
  String get contactListCopyId;

  /// No description provided for @contactListCopied.
  ///
  /// In ru, this message translates to:
  /// **'Скопировано'**
  String get contactListCopied;

  /// No description provided for @contactPickerTitle.
  ///
  /// In ru, this message translates to:
  /// **'Выберите контакты'**
  String get contactPickerTitle;

  /// No description provided for @taskListViewAll.
  ///
  /// In ru, this message translates to:
  /// **'Все задачи'**
  String get taskListViewAll;

  /// No description provided for @taskListViewActiveOnly.
  ///
  /// In ru, this message translates to:
  /// **'Активные задачи'**
  String get taskListViewActiveOnly;

  /// No description provided for @taskListViewActiveFirst.
  ///
  /// In ru, this message translates to:
  /// **'Сначала активные'**
  String get taskListViewActiveFirst;

  /// No description provided for @taskListViewDueTime.
  ///
  /// In ru, this message translates to:
  /// **'По сроку'**
  String get taskListViewDueTime;

  /// No description provided for @changeTaskListViewMode.
  ///
  /// In ru, this message translates to:
  /// **'Изменить вид'**
  String get changeTaskListViewMode;

  /// No description provided for @editTaskListSettings.
  ///
  /// In ru, this message translates to:
  /// **'Настройки списка задач'**
  String get editTaskListSettings;

  /// No description provided for @newTaskList.
  ///
  /// In ru, this message translates to:
  /// **'Новый список задач'**
  String get newTaskList;

  /// No description provided for @taskListNameRequired.
  ///
  /// In ru, this message translates to:
  /// **'Введите название'**
  String get taskListNameRequired;

  /// No description provided for @taskListName.
  ///
  /// In ru, this message translates to:
  /// **'Название'**
  String get taskListName;

  /// No description provided for @cancel.
  ///
  /// In ru, this message translates to:
  /// **'Отмена'**
  String get cancel;

  /// No description provided for @create.
  ///
  /// In ru, this message translates to:
  /// **'Создать'**
  String get create;

  /// No description provided for @save.
  ///
  /// In ru, this message translates to:
  /// **'Сохранить'**
  String get save;

  /// No description provided for @addTaskList.
  ///
  /// In ru, this message translates to:
  /// **'Добавить список задач'**
  String get addTaskList;

  /// No description provided for @tasksListsTitle.
  ///
  /// In ru, this message translates to:
  /// **'Списки задач'**
  String get tasksListsTitle;

  /// No description provided for @taskListOpenDetails.
  ///
  /// In ru, this message translates to:
  /// **'Детали задачи'**
  String get taskListOpenDetails;

  /// No description provided for @taskDetailsExecutor.
  ///
  /// In ru, this message translates to:
  /// **'Исполнитель'**
  String get taskDetailsExecutor;

  /// No description provided for @taskDetailsMe.
  ///
  /// In ru, this message translates to:
  /// **'Я'**
  String get taskDetailsMe;

  /// No description provided for @taskDetailsAssign.
  ///
  /// In ru, this message translates to:
  /// **'Назначить'**
  String get taskDetailsAssign;

  /// No description provided for @taskTileYou.
  ///
  /// In ru, this message translates to:
  /// **'Вы'**
  String get taskTileYou;

  /// No description provided for @taskDetailsDeadline.
  ///
  /// In ru, this message translates to:
  /// **'Дедлайн'**
  String get taskDetailsDeadline;

  /// No description provided for @taskDetailsSetDeadline.
  ///
  /// In ru, this message translates to:
  /// **'Назначить дедлайн'**
  String get taskDetailsSetDeadline;

  /// No description provided for @taskDetailsTime.
  ///
  /// In ru, this message translates to:
  /// **'Время'**
  String get taskDetailsTime;

  /// No description provided for @taskDetailsSetTime.
  ///
  /// In ru, this message translates to:
  /// **'Поставить на время'**
  String get taskDetailsSetTime;

  /// No description provided for @taskDetailsChangeTime.
  ///
  /// In ru, this message translates to:
  /// **'Изменить'**
  String get taskDetailsChangeTime;

  /// No description provided for @taskDetailsDuration30m.
  ///
  /// In ru, this message translates to:
  /// **'30 мин'**
  String get taskDetailsDuration30m;

  /// No description provided for @taskDetailsDuration1h.
  ///
  /// In ru, this message translates to:
  /// **'1 ч'**
  String get taskDetailsDuration1h;

  /// No description provided for @taskDetailsDuration2h.
  ///
  /// In ru, this message translates to:
  /// **'2 ч'**
  String get taskDetailsDuration2h;

  /// No description provided for @userProjectionDescription.
  ///
  /// In ru, this message translates to:
  /// **'Проекция пользователя - это не настоящий пользователь, а некоторая сущность, которая выполняет роль пользователя. Технически с ней можно делать все то же самое, что с пользователем: назначать задачи, приглашать в группы... Однако реальный человек связан со своей проекцией только косвенно. Если существует канал связи с реальным человеком, то по нему можно попытаться доставить контекст проекции. Реальный человек существует как пользователь в базе, то контекст проекции можно передать ему непосредственно.'**
  String get userProjectionDescription;

  /// No description provided for @invitationsPageTitle.
  ///
  /// In ru, this message translates to:
  /// **'Приглашения и знакомства'**
  String get invitationsPageTitle;

  /// No description provided for @invitationsAcquaintanceTitle.
  ///
  /// In ru, this message translates to:
  /// **'Знакомство'**
  String get invitationsAcquaintanceTitle;

  /// No description provided for @invitationsAcquaintanceHint.
  ///
  /// In ru, this message translates to:
  /// **'Покажите этот QR-код при личной встрече. Собеседник отсканирует его и отправит вам ответное приглашение.'**
  String get invitationsAcquaintanceHint;

  /// No description provided for @invitationsShowMyQr.
  ///
  /// In ru, this message translates to:
  /// **'Показать мой QR'**
  String get invitationsShowMyQr;

  /// No description provided for @invitationsSendByQrTitle.
  ///
  /// In ru, this message translates to:
  /// **'Отправить знакомство по чужому QR'**
  String get invitationsSendByQrTitle;

  /// No description provided for @invitationsQrDataLabel.
  ///
  /// In ru, this message translates to:
  /// **'Данные QR-кода собеседника'**
  String get invitationsQrDataLabel;

  /// No description provided for @invitationsSendAcquaintance.
  ///
  /// In ru, this message translates to:
  /// **'Отправить знакомство'**
  String get invitationsSendAcquaintance;

  /// No description provided for @invitationsIncomingTitle.
  ///
  /// In ru, this message translates to:
  /// **'Входящие знакомства'**
  String get invitationsIncomingTitle;

  /// No description provided for @invitationsRefresh.
  ///
  /// In ru, this message translates to:
  /// **'Обновить'**
  String get invitationsRefresh;

  /// No description provided for @invitationsAccept.
  ///
  /// In ru, this message translates to:
  /// **'Принять'**
  String get invitationsAccept;

  /// No description provided for @invitationsDecline.
  ///
  /// In ru, this message translates to:
  /// **'Отклонить'**
  String get invitationsDecline;

  /// No description provided for @invitationsOutgoingTitle.
  ///
  /// In ru, this message translates to:
  /// **'Исходящие приглашения'**
  String get invitationsOutgoingTitle;

  /// No description provided for @invitationsOutgoingEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Нет исходящих приглашений'**
  String get invitationsOutgoingEmpty;

  /// No description provided for @invitationsStatusPending.
  ///
  /// In ru, this message translates to:
  /// **'Ожидает ответа'**
  String get invitationsStatusPending;

  /// No description provided for @invitationsStatusApproved.
  ///
  /// In ru, this message translates to:
  /// **'Одобрено'**
  String get invitationsStatusApproved;

  /// No description provided for @invitationsStatusDeclined.
  ///
  /// In ru, this message translates to:
  /// **'Отклонено'**
  String get invitationsStatusDeclined;

  /// No description provided for @invitationsStatusAccepted.
  ///
  /// In ru, this message translates to:
  /// **'Принято'**
  String get invitationsStatusAccepted;

  /// No description provided for @invitationsStatusCanceled.
  ///
  /// In ru, this message translates to:
  /// **'Отменено'**
  String get invitationsStatusCanceled;

  /// No description provided for @invitationsSentOk.
  ///
  /// In ru, this message translates to:
  /// **'Отправлено'**
  String get invitationsSentOk;

  /// No description provided for @invitationsSendFailedOffline.
  ///
  /// In ru, this message translates to:
  /// **'Не отправлено: нет сети. Повторите попытку'**
  String get invitationsSendFailedOffline;

  /// No description provided for @invitationsSendFailed.
  ///
  /// In ru, this message translates to:
  /// **'Не отправлено. Повторите попытку'**
  String get invitationsSendFailed;

  /// No description provided for @invitationsErrorInvalidQr.
  ///
  /// In ru, this message translates to:
  /// **'Некорректные данные QR-кода'**
  String get invitationsErrorInvalidQr;

  /// No description provided for @invitationsErrorNotFound.
  ///
  /// In ru, this message translates to:
  /// **'Приглашение не найдено'**
  String get invitationsErrorNotFound;

  /// No description provided for @invitationsErrorOffline.
  ///
  /// In ru, this message translates to:
  /// **'Нет сети. Повторите попытку'**
  String get invitationsErrorOffline;

  /// No description provided for @invitationsErrorGeneric.
  ///
  /// In ru, this message translates to:
  /// **'Что-то пошло не так. Повторите попытку'**
  String get invitationsErrorGeneric;

  /// No description provided for @invitationsIncomingLoadFailed.
  ///
  /// In ru, this message translates to:
  /// **'Не удалось загрузить входящие. Повторите попытку'**
  String get invitationsIncomingLoadFailed;

  /// No description provided for @invitationsUnknownSender.
  ///
  /// In ru, this message translates to:
  /// **'Без имени'**
  String get invitationsUnknownSender;

  /// No description provided for @invitationsNoIncoming.
  ///
  /// In ru, this message translates to:
  /// **'Нет входящих приглашений'**
  String get invitationsNoIncoming;

  /// No description provided for @invitationsDomainCreated.
  ///
  /// In ru, this message translates to:
  /// **'Домен создан: {count} участников'**
  String invitationsDomainCreated(int count);

  /// No description provided for @invitationsIncomingDomainJoinTitle.
  ///
  /// In ru, this message translates to:
  /// **'Вход в общий домен'**
  String get invitationsIncomingDomainJoinTitle;

  /// No description provided for @invitationsIncomingDomainJoinBody.
  ///
  /// In ru, this message translates to:
  /// **'Это не новое знакомство: {name} приглашает вас в общий домен. Если примете, он появится среди ваших доменов.'**
  String invitationsIncomingDomainJoinBody(Object name);

  /// No description provided for @invitationsIncomingDomainJoinBodyWithoutName.
  ///
  /// In ru, this message translates to:
  /// **'Это не новое знакомство: вас приглашают в общий домен. Если примете, он появится среди ваших доменов.'**
  String get invitationsIncomingDomainJoinBodyWithoutName;

  /// No description provided for @invitationsScanQr.
  ///
  /// In ru, this message translates to:
  /// **'Сканировать QR'**
  String get invitationsScanQr;

  /// No description provided for @qrScannerTitle.
  ///
  /// In ru, this message translates to:
  /// **'Сканирование QR-кода'**
  String get qrScannerTitle;

  /// No description provided for @qrScannerHint.
  ///
  /// In ru, this message translates to:
  /// **'Наведите камеру на QR-код'**
  String get qrScannerHint;

  /// No description provided for @qrScannerPermissionDenied.
  ///
  /// In ru, this message translates to:
  /// **'Доступ к камере запрещён. Разрешите камеру в настройках системы и повторите попытку.'**
  String get qrScannerPermissionDenied;

  /// No description provided for @qrNotRecognized.
  ///
  /// In ru, this message translates to:
  /// **'QR-код не распознан'**
  String get qrNotRecognized;

  /// No description provided for @invitationsConfirmAcquaintanceTitle.
  ///
  /// In ru, this message translates to:
  /// **'Добавить знакомство?'**
  String get invitationsConfirmAcquaintanceTitle;

  /// No description provided for @invitationsConfirmAcquaintanceBody.
  ///
  /// In ru, this message translates to:
  /// **'Отправить приглашение на знакомство {name}?'**
  String invitationsConfirmAcquaintanceBody(Object name);

  /// No description provided for @invitationsConfirmDomainJoinTitle.
  ///
  /// In ru, this message translates to:
  /// **'Вход в общую группу?'**
  String get invitationsConfirmDomainJoinTitle;

  /// No description provided for @invitationsConfirmDomainJoinBody.
  ///
  /// In ru, this message translates to:
  /// **'Это не новое знакомство: так передают приглашение войти в общую группу.'**
  String get invitationsConfirmDomainJoinBody;

  /// No description provided for @domainInviteAction.
  ///
  /// In ru, this message translates to:
  /// **'Пригласить в группу'**
  String get domainInviteAction;

  /// No description provided for @domainConnectStorageAction.
  ///
  /// In ru, this message translates to:
  /// **'Подключить к хранилищу…'**
  String get domainConnectStorageAction;

  /// No description provided for @storageConnectSheetTitle.
  ///
  /// In ru, this message translates to:
  /// **'Подключить домен к хранилищу'**
  String get storageConnectSheetTitle;

  /// No description provided for @storageConnectPayloadLabel.
  ///
  /// In ru, this message translates to:
  /// **'Данные QR-кода хранилища'**
  String get storageConnectPayloadLabel;

  /// No description provided for @storageConnectContinue.
  ///
  /// In ru, this message translates to:
  /// **'Дальше'**
  String get storageConnectContinue;

  /// No description provided for @storageConnectConfirmTitle.
  ///
  /// In ru, this message translates to:
  /// **'Подключиться к хранилищу?'**
  String get storageConnectConfirmTitle;

  /// No description provided for @storageConnectOfferedBy.
  ///
  /// In ru, this message translates to:
  /// **'Хранилище предлагает {name}'**
  String storageConnectOfferedBy(Object name);

  /// No description provided for @storageConnectStorageAddress.
  ///
  /// In ru, this message translates to:
  /// **'Хранилище: {address}'**
  String storageConnectStorageAddress(Object address);

  /// No description provided for @storageConnectWhatMoves.
  ///
  /// In ru, this message translates to:
  /// **'Правки домена «{domain}» переедут в это хранилище вместе с его задачами. Личные данные и другие домены останутся в вашем домашнем хранилище. Участники домена смогут работать в нём, подключившись к этому хранилищу по той же ссылке.'**
  String storageConnectWhatMoves(Object domain);

  /// No description provided for @storageConnectConnect.
  ///
  /// In ru, this message translates to:
  /// **'Подключиться'**
  String get storageConnectConnect;

  /// No description provided for @storageConnectSecretTitle.
  ///
  /// In ru, this message translates to:
  /// **'Введите ваш секрет'**
  String get storageConnectSecretTitle;

  /// No description provided for @storageConnectSecretLabel.
  ///
  /// In ru, this message translates to:
  /// **'Секрет'**
  String get storageConnectSecretLabel;

  /// No description provided for @storageConnectSecretHint.
  ///
  /// In ru, this message translates to:
  /// **'Секрет не сохраняется на устройстве — он нужен, чтобы создать вашу учётную запись в предлагаемом хранилище.'**
  String get storageConnectSecretHint;

  /// No description provided for @storageConnectSuccess.
  ///
  /// In ru, this message translates to:
  /// **'Домен переезжает в новое хранилище'**
  String get storageConnectSuccess;

  /// No description provided for @storageConnectFailed.
  ///
  /// In ru, this message translates to:
  /// **'Не удалось подключить хранилище'**
  String get storageConnectFailed;

  /// No description provided for @domainInvitationsTitle.
  ///
  /// In ru, this message translates to:
  /// **'Приглашения'**
  String get domainInvitationsTitle;

  /// No description provided for @domainInviteProposal.
  ///
  /// In ru, this message translates to:
  /// **'{inviter} приглашает {invitee}'**
  String domainInviteProposal(Object invitee, Object inviter);

  /// No description provided for @domainInviteApprove.
  ///
  /// In ru, this message translates to:
  /// **'Согласен'**
  String get domainInviteApprove;

  /// No description provided for @domainInviteReject.
  ///
  /// In ru, this message translates to:
  /// **'Не согласен'**
  String get domainInviteReject;

  /// No description provided for @domainInviteWithdraw.
  ///
  /// In ru, this message translates to:
  /// **'Отозвать'**
  String get domainInviteWithdraw;

  /// No description provided for @domainInviteSent.
  ///
  /// In ru, this message translates to:
  /// **'Приглашение отправлено'**
  String get domainInviteSent;

  /// No description provided for @domainInviteCard.
  ///
  /// In ru, this message translates to:
  /// **'Приглашение в группу «{domain}»'**
  String domainInviteCard(Object domain);

  /// No description provided for @domainInviteFrom.
  ///
  /// In ru, this message translates to:
  /// **'от {name}'**
  String domainInviteFrom(Object name);

  /// No description provided for @domainInviteNoCandidates.
  ///
  /// In ru, this message translates to:
  /// **'Приглашать некого — сначала добавьте знакомых'**
  String get domainInviteNoCandidates;

  /// No description provided for @confirm.
  ///
  /// In ru, this message translates to:
  /// **'Подтвердить'**
  String get confirm;

  /// No description provided for @notificationsPageTitle.
  ///
  /// In ru, this message translates to:
  /// **'Уведомления'**
  String get notificationsPageTitle;

  /// No description provided for @notificationsRulesTitle.
  ///
  /// In ru, this message translates to:
  /// **'Правила уведомлений'**
  String get notificationsRulesTitle;

  /// No description provided for @notificationsRulesHint.
  ///
  /// In ru, this message translates to:
  /// **'Определите, о каких событиях и от кого вы хотите получать уведомления.'**
  String get notificationsRulesHint;

  /// No description provided for @notificationsAddRule.
  ///
  /// In ru, this message translates to:
  /// **'Добавить правило (задачи и приглашения)'**
  String get notificationsAddRule;

  /// No description provided for @notificationsPublishRules.
  ///
  /// In ru, this message translates to:
  /// **'Выгрузить правила на сервер (для офлайн-пушей)'**
  String get notificationsPublishRules;

  /// No description provided for @notificationsRecentTitle.
  ///
  /// In ru, this message translates to:
  /// **'Последние уведомления'**
  String get notificationsRecentTitle;

  /// No description provided for @notificationsEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Пока нет уведомлений'**
  String get notificationsEmpty;

  /// No description provided for @notificationsEventTaskAssigned.
  ///
  /// In ru, this message translates to:
  /// **'Назначение задачи'**
  String get notificationsEventTaskAssigned;

  /// No description provided for @notificationsEventTaskCompleted.
  ///
  /// In ru, this message translates to:
  /// **'Задача завершена'**
  String get notificationsEventTaskCompleted;

  /// No description provided for @notificationsEventInvitation.
  ///
  /// In ru, this message translates to:
  /// **'Приглашение'**
  String get notificationsEventInvitation;

  /// No description provided for @notificationsFromAll.
  ///
  /// In ru, this message translates to:
  /// **'все события'**
  String get notificationsFromAll;

  /// No description provided for @notificationsActorsFrom.
  ///
  /// In ru, this message translates to:
  /// **'от всех'**
  String get notificationsActorsFrom;

  /// No description provided for @notificationsActorsCount.
  ///
  /// In ru, this message translates to:
  /// **'от {count} польз.'**
  String notificationsActorsCount(int count);

  /// No description provided for @notificationsAllDomains.
  ///
  /// In ru, this message translates to:
  /// **'все группы'**
  String get notificationsAllDomains;

  /// No description provided for @notificationsDomainsCount.
  ///
  /// In ru, this message translates to:
  /// **'{count} групп'**
  String notificationsDomainsCount(int count);

  /// No description provided for @notificationsFrom.
  ///
  /// In ru, this message translates to:
  /// **'от {actor}'**
  String notificationsFrom(String actor);

  /// No description provided for @lifeTimelineModePersonal.
  ///
  /// In ru, this message translates to:
  /// **'Лично'**
  String get lifeTimelineModePersonal;

  /// No description provided for @lifeTimelineModeGroup.
  ///
  /// In ru, this message translates to:
  /// **'Группа'**
  String get lifeTimelineModeGroup;

  /// No description provided for @lifeTimelineHints.
  ///
  /// In ru, this message translates to:
  /// **'Подсказки контекста'**
  String get lifeTimelineHints;

  /// No description provided for @lifeTimelineParticipants.
  ///
  /// In ru, this message translates to:
  /// **'Участники'**
  String get lifeTimelineParticipants;

  /// No description provided for @lifeTimelineNoHints.
  ///
  /// In ru, this message translates to:
  /// **'Движок не нашёл подсказок'**
  String get lifeTimelineNoHints;

  /// No description provided for @lifeTimelineEnergy.
  ///
  /// In ru, this message translates to:
  /// **'Энергия'**
  String get lifeTimelineEnergy;

  /// No description provided for @lifeTimelineMood.
  ///
  /// In ru, this message translates to:
  /// **'Настроение'**
  String get lifeTimelineMood;

  /// No description provided for @notificationsChannelName.
  ///
  /// In ru, this message translates to:
  /// **'События'**
  String get notificationsChannelName;

  /// No description provided for @notificationsOpenAction.
  ///
  /// In ru, this message translates to:
  /// **'Открыть'**
  String get notificationsOpenAction;

  /// No description provided for @pushTaskAssignedBody.
  ///
  /// In ru, this message translates to:
  /// **'{actor}: назначена задача'**
  String pushTaskAssignedBody(String actor);

  /// No description provided for @pushTaskAssignedNoActor.
  ///
  /// In ru, this message translates to:
  /// **'Вам назначена задача'**
  String get pushTaskAssignedNoActor;

  /// No description provided for @pushTaskCompletedBody.
  ///
  /// In ru, this message translates to:
  /// **'{actor}: задача выполнена'**
  String pushTaskCompletedBody(String actor);

  /// No description provided for @pushTaskCompletedNoActor.
  ///
  /// In ru, this message translates to:
  /// **'Задача выполнена'**
  String get pushTaskCompletedNoActor;

  /// No description provided for @pushTaskUncompletedBody.
  ///
  /// In ru, this message translates to:
  /// **'{actor}: задача снова в работе'**
  String pushTaskUncompletedBody(String actor);

  /// No description provided for @pushTaskUncompletedNoActor.
  ///
  /// In ru, this message translates to:
  /// **'Задача снова в работе'**
  String get pushTaskUncompletedNoActor;

  /// No description provided for @syncBlockedAuthTitle.
  ///
  /// In ru, this message translates to:
  /// **'Изменения не синхронизируются'**
  String get syncBlockedAuthTitle;

  /// No description provided for @syncBlockedAuthBody.
  ///
  /// In ru, this message translates to:
  /// **'Сохранены только на этом устройстве: не удалось войти в удалённое хранилище. Выйдите и войдите снова с верным секретом.'**
  String get syncBlockedAuthBody;

  /// No description provided for @syncBlockedSchemaBody.
  ///
  /// In ru, this message translates to:
  /// **'Хранилище обновлено новой версией приложения. Обновите приложение — изменения сохранены на устройстве и уйдут после обновления.'**
  String get syncBlockedSchemaBody;

  /// No description provided for @syncBlockedDismiss.
  ///
  /// In ru, this message translates to:
  /// **'Скрыть'**
  String get syncBlockedDismiss;

  /// No description provided for @syncActivitySyncing.
  ///
  /// In ru, this message translates to:
  /// **'Синхронизация…'**
  String get syncActivitySyncing;

  /// No description provided for @syncActivityOffline.
  ///
  /// In ru, this message translates to:
  /// **'Нет сети — изменения сохранены на устройстве'**
  String get syncActivityOffline;

  /// No description provided for @syncActivityDeferred.
  ///
  /// In ru, this message translates to:
  /// **'Синхронизация отложена'**
  String get syncActivityDeferred;

  /// No description provided for @syncActivityError.
  ///
  /// In ru, this message translates to:
  /// **'Ошибка синхронизации'**
  String get syncActivityError;

  /// No description provided for @taskNotConfirmedTooltip.
  ///
  /// In ru, this message translates to:
  /// **'Правка ещё не подтверждена сервером'**
  String get taskNotConfirmedTooltip;

  /// No description provided for @acquaintanceQrFillProfile.
  ///
  /// In ru, this message translates to:
  /// **'Заполните имя в профиле, чтобы показать QR-код знакомства'**
  String get acquaintanceQrFillProfile;

  /// No description provided for @settingsPageName.
  ///
  /// In ru, this message translates to:
  /// **'Настройки'**
  String get settingsPageName;

  /// No description provided for @settingsSectionTheme.
  ///
  /// In ru, this message translates to:
  /// **'Тема'**
  String get settingsSectionTheme;

  /// No description provided for @themeLight.
  ///
  /// In ru, this message translates to:
  /// **'Светлая'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In ru, this message translates to:
  /// **'Тёмная'**
  String get themeDark;

  /// No description provided for @themeSystem.
  ///
  /// In ru, this message translates to:
  /// **'Системная'**
  String get themeSystem;

  /// No description provided for @settingsSectionLanguage.
  ///
  /// In ru, this message translates to:
  /// **'Язык'**
  String get settingsSectionLanguage;

  /// No description provided for @languageSystem.
  ///
  /// In ru, this message translates to:
  /// **'Системный'**
  String get languageSystem;

  /// No description provided for @languageRussian.
  ///
  /// In ru, this message translates to:
  /// **'Русский'**
  String get languageRussian;

  /// No description provided for @languageEnglish.
  ///
  /// In ru, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// No description provided for @settingsSectionStorages.
  ///
  /// In ru, this message translates to:
  /// **'Удалённые хранилища'**
  String get settingsSectionStorages;

  /// No description provided for @settingsStoragesEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Пока нет подключённых хранилищ — подключаются при входе'**
  String get settingsStoragesEmpty;

  /// No description provided for @settingsStorageDisabled.
  ///
  /// In ru, this message translates to:
  /// **'отключено'**
  String get settingsStorageDisabled;

  /// No description provided for @settingsSectionAbout.
  ///
  /// In ru, this message translates to:
  /// **'О приложении'**
  String get settingsSectionAbout;

  /// No description provided for @settingsAboutApp.
  ///
  /// In ru, this message translates to:
  /// **'Приложение'**
  String get settingsAboutApp;

  /// No description provided for @settingsAboutVersion.
  ///
  /// In ru, this message translates to:
  /// **'Версия'**
  String get settingsAboutVersion;

  /// No description provided for @settingsAboutBuild.
  ///
  /// In ru, this message translates to:
  /// **'Сборка'**
  String get settingsAboutBuild;

  /// No description provided for @captureCoreLabel.
  ///
  /// In ru, this message translates to:
  /// **'Записать мысль'**
  String get captureCoreLabel;

  /// No description provided for @captureHoldHint.
  ///
  /// In ru, this message translates to:
  /// **'Зажмите, чтобы наговорить'**
  String get captureHoldHint;

  /// No description provided for @textCaptureTitle.
  ///
  /// In ru, this message translates to:
  /// **'Записать мысль'**
  String get textCaptureTitle;

  /// No description provided for @textCaptureHint.
  ///
  /// In ru, this message translates to:
  /// **'Мысль…'**
  String get textCaptureHint;

  /// No description provided for @textCaptureSave.
  ///
  /// In ru, this message translates to:
  /// **'Сохранить'**
  String get textCaptureSave;

  /// No description provided for @captureMarkerBranch.
  ///
  /// In ru, this message translates to:
  /// **'Ветка'**
  String get captureMarkerBranch;

  /// No description provided for @captureMarkerImportant.
  ///
  /// In ru, this message translates to:
  /// **'Важно'**
  String get captureMarkerImportant;

  /// No description provided for @captureMarkerQuestion.
  ///
  /// In ru, this message translates to:
  /// **'Вопрос'**
  String get captureMarkerQuestion;

  /// No description provided for @captureRecordingStarted.
  ///
  /// In ru, this message translates to:
  /// **'Запись началась'**
  String get captureRecordingStarted;

  /// No description provided for @captureSavedAnnouncement.
  ///
  /// In ru, this message translates to:
  /// **'Мысль сохранена, {time}'**
  String captureSavedAnnouncement(String time);

  /// No description provided for @captureSavedTitle.
  ///
  /// In ru, this message translates to:
  /// **'Мысль сохранена'**
  String get captureSavedTitle;

  /// No description provided for @captureMarkersCount.
  ///
  /// In ru, this message translates to:
  /// **'{count} маркеров'**
  String captureMarkersCount(int count);

  /// No description provided for @captureOpenWorkshop.
  ///
  /// In ru, this message translates to:
  /// **'Открыть Мастерскую'**
  String get captureOpenWorkshop;

  /// No description provided for @captureErrorMicDenied.
  ///
  /// In ru, this message translates to:
  /// **'Нужен доступ к микрофону'**
  String get captureErrorMicDenied;

  /// No description provided for @captureErrorMicStart.
  ///
  /// In ru, this message translates to:
  /// **'Не удалось начать запись'**
  String get captureErrorMicStart;

  /// No description provided for @captureErrorRecording.
  ///
  /// In ru, this message translates to:
  /// **'Запись не удалась'**
  String get captureErrorRecording;

  /// No description provided for @navTabWorkshop.
  ///
  /// In ru, this message translates to:
  /// **'Мастерская'**
  String get navTabWorkshop;

  /// No description provided for @workshopTitle.
  ///
  /// In ru, this message translates to:
  /// **'Мастерская'**
  String get workshopTitle;

  /// No description provided for @workshopEmpty.
  ///
  /// In ru, this message translates to:
  /// **'Мыслей пока нет — зажмите кнопку в центре нижней панели'**
  String get workshopEmpty;

  /// No description provided for @workshopInboxSection.
  ///
  /// In ru, this message translates to:
  /// **'Неразобранные'**
  String get workshopInboxSection;

  /// No description provided for @workshopArchiveSection.
  ///
  /// In ru, this message translates to:
  /// **'Архив'**
  String get workshopArchiveSection;

  /// No description provided for @workshopInboxCard.
  ///
  /// In ru, this message translates to:
  /// **'Неразобранные мысли · {count}'**
  String workshopInboxCard(int count);

  /// No description provided for @workshopAudioBudget.
  ///
  /// In ru, this message translates to:
  /// **'Аудио: {count} файлов · {size}'**
  String workshopAudioBudget(int count, String size);

  /// No description provided for @workshopPlaying.
  ///
  /// In ru, this message translates to:
  /// **'Играет'**
  String get workshopPlaying;

  /// No description provided for @workshopPlayA11y.
  ///
  /// In ru, this message translates to:
  /// **'Воспроизвести'**
  String get workshopPlayA11y;

  /// No description provided for @workshopSourceUnavailable.
  ///
  /// In ru, this message translates to:
  /// **'Исходник недоступен: на web аудио хранится до перезагрузки вкладки'**
  String get workshopSourceUnavailable;

  /// No description provided for @workshopArchiveAction.
  ///
  /// In ru, this message translates to:
  /// **'В архив'**
  String get workshopArchiveAction;

  /// No description provided for @workshopUnarchiveAction.
  ///
  /// In ru, this message translates to:
  /// **'Вернуть'**
  String get workshopUnarchiveAction;

  /// No description provided for @workshopDeleteAction.
  ///
  /// In ru, this message translates to:
  /// **'Удалить'**
  String get workshopDeleteAction;

  /// No description provided for @thoughtStatusRecording.
  ///
  /// In ru, this message translates to:
  /// **'Записывается'**
  String get thoughtStatusRecording;

  /// No description provided for @thoughtStatusWaiting.
  ///
  /// In ru, this message translates to:
  /// **'Ждёт расшифровки'**
  String get thoughtStatusWaiting;

  /// No description provided for @thoughtStatusTranscribed.
  ///
  /// In ru, this message translates to:
  /// **'Расшифровано'**
  String get thoughtStatusTranscribed;

  /// No description provided for @thoughtStatusClassified.
  ///
  /// In ru, this message translates to:
  /// **'Готово к решению'**
  String get thoughtStatusClassified;

  /// No description provided for @thoughtStatusScheduled.
  ///
  /// In ru, this message translates to:
  /// **'Запланировано'**
  String get thoughtStatusScheduled;

  /// No description provided for @thoughtStatusArchived.
  ///
  /// In ru, this message translates to:
  /// **'В архиве'**
  String get thoughtStatusArchived;

  /// No description provided for @thoughtStatusFailed.
  ///
  /// In ru, this message translates to:
  /// **'Не записалось'**
  String get thoughtStatusFailed;

  /// No description provided for @thoughtEndReasonCall.
  ///
  /// In ru, this message translates to:
  /// **'Прервано звонком'**
  String get thoughtEndReasonCall;

  /// No description provided for @thoughtEndReasonBackground.
  ///
  /// In ru, this message translates to:
  /// **'Прервано сворачиванием'**
  String get thoughtEndReasonBackground;

  /// No description provided for @thoughtEndReasonCrash.
  ///
  /// In ru, this message translates to:
  /// **'Прервано сбоем'**
  String get thoughtEndReasonCrash;

  /// No description provided for @thoughtEndReasonLimit.
  ///
  /// In ru, this message translates to:
  /// **'Достигнут лимит записи'**
  String get thoughtEndReasonLimit;

  /// No description provided for @thoughtEndReasonError.
  ///
  /// In ru, this message translates to:
  /// **'Ошибка записи'**
  String get thoughtEndReasonError;

  /// No description provided for @thoughtEndReasonLost.
  ///
  /// In ru, this message translates to:
  /// **'Исходник потерян'**
  String get thoughtEndReasonLost;

  /// No description provided for @personalDomainTitle.
  ///
  /// In ru, this message translates to:
  /// **'Личное'**
  String get personalDomainTitle;

  /// No description provided for @workshopSizeKb.
  ///
  /// In ru, this message translates to:
  /// **'{n} КБ'**
  String workshopSizeKb(int n);

  /// No description provided for @workshopSizeMb.
  ///
  /// In ru, this message translates to:
  /// **'{n} МБ'**
  String workshopSizeMb(String n);

  /// No description provided for @settingsSectionMesh.
  ///
  /// In ru, this message translates to:
  /// **'Локальная сеть'**
  String get settingsSectionMesh;

  /// No description provided for @settingsMeshOpen.
  ///
  /// In ru, this message translates to:
  /// **'Устройства и сопряжение'**
  String get settingsMeshOpen;

  /// No description provided for @meshPageTitle.
  ///
  /// In ru, this message translates to:
  /// **'Обмен по локальной сети'**
  String get meshPageTitle;

  /// No description provided for @meshEnabledLabel.
  ///
  /// In ru, this message translates to:
  /// **'Обмен по локальной сети'**
  String get meshEnabledLabel;

  /// No description provided for @meshEnabledHint.
  ///
  /// In ru, this message translates to:
  /// **'Передаёт изменения напрямую между сопряжёнными вашими устройствами в одной Wi‑Fi сети. Облако по-прежнему хранит всё как раньше.'**
  String get meshEnabledHint;

  /// No description provided for @meshDeviceLabel.
  ///
  /// In ru, this message translates to:
  /// **'Это устройство'**
  String get meshDeviceLabel;

  /// No description provided for @meshBeaconHealthy.
  ///
  /// In ru, this message translates to:
  /// **'Маяк: работает'**
  String get meshBeaconHealthy;

  /// No description provided for @meshBeaconSendError.
  ///
  /// In ru, this message translates to:
  /// **'Маяк: сеть блокирует обнаружение — сопряжение по QR-коду работает'**
  String get meshBeaconSendError;

  /// No description provided for @meshPairingSection.
  ///
  /// In ru, this message translates to:
  /// **'Сопряжение устройства'**
  String get meshPairingSection;

  /// No description provided for @meshPairingHint.
  ///
  /// In ru, this message translates to:
  /// **'Покажите код этого устройства и отсканируйте его вторым устройством или вставьте код другого устройства ниже.'**
  String get meshPairingHint;

  /// No description provided for @meshShowQr.
  ///
  /// In ru, this message translates to:
  /// **'Показать мой код'**
  String get meshShowQr;

  /// No description provided for @meshScanQr.
  ///
  /// In ru, this message translates to:
  /// **'Сканировать код'**
  String get meshScanQr;

  /// No description provided for @meshPayloadHint.
  ///
  /// In ru, this message translates to:
  /// **'Код с другого устройства'**
  String get meshPayloadHint;

  /// No description provided for @meshConnectButton.
  ///
  /// In ru, this message translates to:
  /// **'Сопрячь'**
  String get meshConnectButton;

  /// No description provided for @meshQrDialogTitle.
  ///
  /// In ru, this message translates to:
  /// **'Код сопряжения'**
  String get meshQrDialogTitle;

  /// No description provided for @meshQrDialogHint.
  ///
  /// In ru, this message translates to:
  /// **'Отсканируйте этот код на другом устройстве.'**
  String get meshQrDialogHint;

  /// No description provided for @meshQrDialogUnavailable.
  ///
  /// In ru, this message translates to:
  /// **'Mesh выключен — включите обмен, чтобы показать код'**
  String get meshQrDialogUnavailable;

  /// No description provided for @meshPairingWaiting.
  ///
  /// In ru, this message translates to:
  /// **'Ожидаем подтверждение на другом устройстве…'**
  String get meshPairingWaiting;

  /// No description provided for @meshPairingSuccess.
  ///
  /// In ru, this message translates to:
  /// **'Сопряжено с {name}'**
  String meshPairingSuccess(String name);

  /// No description provided for @meshPairingFailed.
  ///
  /// In ru, this message translates to:
  /// **'Сопряжение не удалось'**
  String get meshPairingFailed;

  /// No description provided for @meshIncomingTitle.
  ///
  /// In ru, this message translates to:
  /// **'Запрос сопряжения'**
  String get meshIncomingTitle;

  /// No description provided for @meshIncomingText.
  ///
  /// In ru, this message translates to:
  /// **'Устройство «{name}» хочет сопрячься с этим по локальной сети.'**
  String meshIncomingText(String name);

  /// No description provided for @meshApprove.
  ///
  /// In ru, this message translates to:
  /// **'Подтвердить'**
  String get meshApprove;

  /// No description provided for @meshReject.
  ///
  /// In ru, this message translates to:
  /// **'Отклонить'**
  String get meshReject;

  /// No description provided for @meshPeersSection.
  ///
  /// In ru, this message translates to:
  /// **'Сопряжённые устройства'**
  String get meshPeersSection;

  /// No description provided for @meshNoPeers.
  ///
  /// In ru, this message translates to:
  /// **'Пока нет сопряжённых устройств'**
  String get meshNoPeers;

  /// No description provided for @meshPeerConnected.
  ///
  /// In ru, this message translates to:
  /// **'на связи'**
  String get meshPeerConnected;

  /// No description provided for @meshPeerOffline.
  ///
  /// In ru, this message translates to:
  /// **'не в сети'**
  String get meshPeerOffline;

  /// No description provided for @meshUnpair.
  ///
  /// In ru, this message translates to:
  /// **'Забыть'**
  String get meshUnpair;

  /// No description provided for @meshUnpairConfirmTitle.
  ///
  /// In ru, this message translates to:
  /// **'Забыть устройство?'**
  String get meshUnpairConfirmTitle;

  /// No description provided for @meshUnpairConfirmText.
  ///
  /// In ru, this message translates to:
  /// **'Устройство {name} больше не будет получать изменения с этого. Отключите его и на другом устройстве.'**
  String meshUnpairConfirmText(String name);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ru'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ru':
      return AppLocalizationsRu();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
