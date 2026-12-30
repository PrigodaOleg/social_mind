// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get applicationTitle => 'Kinnee';

  @override
  String get navTabTimeline => 'Schedule';

  @override
  String get navTabDashboard => 'Summary';

  @override
  String get navTabMore => 'More';

  @override
  String get userProfilePageName => 'Profile';

  @override
  String get taskListPageName => 'Tasks';

  @override
  String get taskListsPageName => 'Task lists';

  @override
  String get taskListSyncPendingHint =>
      'This list is not on this device yet — it will arrive with sync';

  @override
  String get taskListDefaultName => 'New task list';

  @override
  String get domainListPageName => 'Groups';

  @override
  String get dashboardAllGroups => 'All groups';

  @override
  String get dashboardEmptyGroups => 'No groups yet — meet by QR code';

  @override
  String get dashboardMoreMenu => 'More';

  @override
  String get dashboardKpiTitle => 'What\'s up';

  @override
  String get dashboardTodayTitle => 'Today';

  @override
  String get dashboardTodayEmpty => 'All clear for today';

  @override
  String get dashboardOverdueTitle => 'Overdue';

  @override
  String get dashboardIncomingTitle => 'Incoming';

  @override
  String get dashboardBacklogTitle => 'Unsorted';

  @override
  String get menuNotificationRules => 'Notification rules';

  @override
  String get signOutAction => 'Sign out';

  @override
  String get signOutConfirmTitle => 'Sign out?';

  @override
  String get signOutConfirmBody =>
      'You will need your ID and secret to sign in again.';

  @override
  String get domainListEmpty => 'Nobody here yet. Tap + to add a domain';

  @override
  String get renameDomain => 'Rename';

  @override
  String get newDomainDialogTitle => 'New group';

  @override
  String get domainName => 'Name';

  @override
  String get domainNameRequired => 'Enter a name';

  @override
  String get domainMembersTitle => 'Members';

  @override
  String get domainMemberYou => 'You';

  @override
  String get domainMemberUnknown => '…';

  @override
  String get taskListsEmpty => 'No task lists yet. Tap + to create one';

  @override
  String get addTaskHint => 'Add new task';

  @override
  String get loginHelloLabel => 'Hi there';

  @override
  String get loginActionLabel => 'Login as:';

  @override
  String get loginPutIdHintText => 'Put user ID to authenticate';

  @override
  String get loginExistingUserButtonText => 'Existing user';

  @override
  String get loginHomeStorageLabel => 'Home storage';

  @override
  String get loginHomeStorageHint => 'Your data is stored here';

  @override
  String get loginErrorInvalidCredentials =>
      'Wrong ID or secret — check them and the storage';

  @override
  String get loginErrorStorageUnavailable =>
      'Storage is unavailable — check the network and try again';

  @override
  String get loginErrorStorageNotConfigured =>
      'Storage is not configured in this build';

  @override
  String get loginStorageNameFirebase => 'Firebase';

  @override
  String get loginStorageNameAppwrite => 'Appwrite';

  @override
  String get loginStorageNameSupabase => 'Supabase';

  @override
  String get loginStorageNotOffered =>
      'not enabled yet — after strict access rules and availability check from RF';

  @override
  String get loginStorageNoPushes => 'no push notifications';

  @override
  String get loginExistingUserActionLabel => 'Please input your ID';

  @override
  String get loginNewUserButtonText => 'New user';

  @override
  String get loginBlankUserButtonText => 'Try it out';

  @override
  String get loginMergeDataLabel => 'Merge previous user\'s data';

  @override
  String get loginMergeDataHint =>
      'Domains and task lists created under the temporary user will join this account';

  @override
  String get loginStorageModalTooltip => 'Storage settings';

  @override
  String get loginStorageModalTitle => 'Storages';

  @override
  String get loginStorageModalHint =>
      'Applies to the user you create or log in with';

  @override
  String get loginStorageUsedLabel => 'Storages in use';

  @override
  String get loginStorageConnectionLabel => 'Connection settings';

  @override
  String get loginStorageInstanceLabel => 'Project / instance';

  @override
  String get loginStorageKeyLabel => 'Access key (anon key)';

  @override
  String get loginStorageModalDone => 'Done';

  @override
  String get profileConvertAction => 'Make a regular user';

  @override
  String get profileConvertHint =>
      'Your data stays. The account is created in your home storage with these credentials.';

  @override
  String get profileConvertNameLabel => 'Name';

  @override
  String get profileConvertSecretLabel => 'Secret';

  @override
  String get profileConvertDone => 'User is now a regular one';

  @override
  String get loginSaveCredentialsTitle => 'Save user id?';

  @override
  String saveCredentialsUserValue(String name) {
    return 'user: $name';
  }

  @override
  String saveCredentialsDateCreated(DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return 'date created: $dateString';
  }

  @override
  String saveCredentialsShareText(String name, DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return 'Kinnee user credentials:\nuser name: $name\ndate created: $dateString';
  }

  @override
  String get unknownPageText => 'The requested page does not exist';

  @override
  String get unknownPageTitle => 'Unknown page';

  @override
  String get contactListPageName => 'Contacts';

  @override
  String get contactListEmpty => 'No contacts yet';

  @override
  String get contactListAdd => 'Add contact';

  @override
  String get contactListDelete => 'Delete';

  @override
  String contactListDeleteConfirm(Object name) {
    return 'Delete contact \"$name\"?';
  }

  @override
  String get contactListAliasLabel => 'Alias';

  @override
  String get contactListCopyId => 'Copy ID';

  @override
  String get contactListCopied => 'Copied';

  @override
  String get contactPickerTitle => 'Choose contacts';

  @override
  String get taskListViewAll => 'All tasks';

  @override
  String get taskListViewActiveOnly => 'Active tasks';

  @override
  String get taskListViewActiveFirst => 'Active first';

  @override
  String get taskListViewDueTime => 'Due time';

  @override
  String get changeTaskListViewMode => 'Change view';

  @override
  String get editTaskListSettings => 'Edit list settings';

  @override
  String get newTaskList => 'New task list';

  @override
  String get taskListNameRequired => 'Enter a name';

  @override
  String get taskListName => 'Name';

  @override
  String get cancel => 'Cancel';

  @override
  String get create => 'Create';

  @override
  String get save => 'Save';

  @override
  String get addTaskList => 'Add task list';

  @override
  String get tasksListsTitle => 'Task lists';

  @override
  String get taskListOpenDetails => 'Task details';

  @override
  String get taskDetailsExecutor => 'Assignee';

  @override
  String get taskDetailsMe => 'Me';

  @override
  String get taskDetailsAssign => 'Assign';

  @override
  String get taskTileYou => 'You';

  @override
  String get taskDetailsDeadline => 'Deadline';

  @override
  String get taskDetailsSetDeadline => 'Set deadline';

  @override
  String get taskDetailsTime => 'Time';

  @override
  String get taskDetailsSetTime => 'Schedule time';

  @override
  String get taskDetailsChangeTime => 'Change';

  @override
  String get taskDetailsDuration30m => '30 min';

  @override
  String get taskDetailsDuration1h => '1 h';

  @override
  String get taskDetailsDuration2h => '2 h';

  @override
  String get userProjectionDescription =>
      'A user projection is not a real user, but an entity that plays the user\'s role. Technically, you can do everything with it that you can do with a user: assign tasks, invite to groups, etc. However, the real person is only indirectly connected to their projection. If there is a communication channel with the real person, the projection\'s context can be delivered through it. If the real person exists as a user in the database, the context can be passed to them directly.';

  @override
  String get invitationsPageTitle => 'Invitations and acquaintances';

  @override
  String get invitationsAcquaintanceTitle => 'Acquaintance';

  @override
  String get invitationsAcquaintanceHint =>
      'Show this QR code when meeting in person. The other person will scan it and send you a reply invitation.';

  @override
  String get invitationsShowMyQr => 'Show my QR';

  @override
  String get invitationsSendByQrTitle =>
      'Send acquaintance by someone else\'s QR';

  @override
  String get invitationsQrDataLabel => 'QR code data of the other person';

  @override
  String get invitationsSendAcquaintance => 'Send acquaintance';

  @override
  String get invitationsIncomingTitle => 'Incoming acquaintances';

  @override
  String get invitationsRefresh => 'Refresh';

  @override
  String get invitationsAccept => 'Accept';

  @override
  String get invitationsDecline => 'Decline';

  @override
  String get invitationsOutgoingTitle => 'Outgoing invitations';

  @override
  String get invitationsOutgoingEmpty => 'No outgoing invitations';

  @override
  String get invitationsStatusPending => 'Pending';

  @override
  String get invitationsStatusApproved => 'Approved';

  @override
  String get invitationsStatusDeclined => 'Declined';

  @override
  String get invitationsStatusAccepted => 'Accepted';

  @override
  String get invitationsStatusCanceled => 'Canceled';

  @override
  String get invitationsSentOk => 'Sent';

  @override
  String get invitationsSendFailedOffline => 'Not sent: no network. Try again';

  @override
  String get invitationsSendFailed => 'Not sent. Try again';

  @override
  String get invitationsErrorInvalidQr => 'Invalid QR code data';

  @override
  String get invitationsErrorNotFound => 'Invitation not found';

  @override
  String get invitationsErrorOffline => 'No network connection. Try again';

  @override
  String get invitationsErrorGeneric => 'Something went wrong. Try again';

  @override
  String get invitationsIncomingLoadFailed =>
      'Couldn\'t load incoming invitations. Try again';

  @override
  String get invitationsUnknownSender => 'Unknown name';

  @override
  String get invitationsNoIncoming => 'No incoming invitations';

  @override
  String invitationsDomainCreated(int count) {
    return 'Domain created: $count participants';
  }

  @override
  String get invitationsIncomingDomainJoinTitle => 'Joining a shared domain';

  @override
  String invitationsIncomingDomainJoinBody(Object name) {
    return 'This is not a new acquaintance: $name invites you to join a shared domain. If you accept, it will appear among your domains.';
  }

  @override
  String get invitationsIncomingDomainJoinBodyWithoutName =>
      'This is not a new acquaintance: you are invited to join a shared domain. If you accept, it will appear among your domains.';

  @override
  String get invitationsScanQr => 'Scan QR';

  @override
  String get qrScannerTitle => 'Scan QR code';

  @override
  String get qrScannerHint => 'Point the camera at the QR code';

  @override
  String get qrScannerPermissionDenied =>
      'Camera access is denied. Allow camera access in system settings and try again.';

  @override
  String get qrNotRecognized => 'QR code is not recognized';

  @override
  String get invitationsConfirmAcquaintanceTitle => 'Add acquaintance?';

  @override
  String invitationsConfirmAcquaintanceBody(Object name) {
    return 'Send an acquaintance invitation to $name?';
  }

  @override
  String get invitationsConfirmDomainJoinTitle => 'Join a shared group?';

  @override
  String get invitationsConfirmDomainJoinBody =>
      'This is not a new acquaintance: this code carries an invitation to join a shared group.';

  @override
  String get domainInviteAction => 'Invite to group';

  @override
  String get domainConnectStorageAction => 'Connect to storage…';

  @override
  String get storageConnectSheetTitle => 'Connect domain to a storage';

  @override
  String get storageConnectPayloadLabel => 'Storage QR data';

  @override
  String get storageConnectContinue => 'Continue';

  @override
  String get storageConnectConfirmTitle => 'Connect to this storage?';

  @override
  String storageConnectOfferedBy(Object name) {
    return 'Storage offered by $name';
  }

  @override
  String storageConnectStorageAddress(Object address) {
    return 'Storage: $address';
  }

  @override
  String storageConnectWhatMoves(Object domain) {
    return 'Edits of the group “$domain” and its tasks will move to this storage. Your personal data and other groups stay in your home storage. Group members will be able to work in it after connecting to this storage with the same link.';
  }

  @override
  String get storageConnectConnect => 'Connect';

  @override
  String get storageConnectSecretTitle => 'Enter your secret';

  @override
  String get storageConnectSecretLabel => 'Secret';

  @override
  String get storageConnectSecretHint =>
      'The secret is never stored on the device — it is needed to create your account in the offered storage.';

  @override
  String get storageConnectSuccess => 'The group is moving to the new storage';

  @override
  String get storageConnectFailed => 'Could not connect the storage';

  @override
  String get domainInvitationsTitle => 'Invitations';

  @override
  String domainInviteProposal(Object invitee, Object inviter) {
    return '$inviter invites $invitee';
  }

  @override
  String get domainInviteApprove => 'Approve';

  @override
  String get domainInviteReject => 'Reject';

  @override
  String get domainInviteWithdraw => 'Withdraw';

  @override
  String get domainInviteSent => 'Invitation sent';

  @override
  String domainInviteCard(Object domain) {
    return 'Invitation to the group “$domain”';
  }

  @override
  String domainInviteFrom(Object name) {
    return 'from $name';
  }

  @override
  String get domainInviteNoCandidates =>
      'No one to invite yet — add acquaintances first';

  @override
  String get confirm => 'Confirm';

  @override
  String get notificationsPageTitle => 'Notifications';

  @override
  String get notificationsRulesTitle => 'Notification rules';

  @override
  String get notificationsRulesHint =>
      'Define which events and from whom you want to receive notifications.';

  @override
  String get notificationsAddRule => 'Add rule (tasks and invitations)';

  @override
  String get notificationsPublishRules =>
      'Publish rules to the server (for offline pushes)';

  @override
  String get notificationsRecentTitle => 'Recent notifications';

  @override
  String get notificationsEmpty => 'No notifications yet';

  @override
  String get notificationsEventTaskAssigned => 'Task assigned';

  @override
  String get notificationsEventTaskCompleted => 'Task completed';

  @override
  String get notificationsEventInvitation => 'Invitation';

  @override
  String get notificationsFromAll => 'all events';

  @override
  String get notificationsActorsFrom => 'from everyone';

  @override
  String notificationsActorsCount(int count) {
    return 'from $count users';
  }

  @override
  String get notificationsAllDomains => 'all groups';

  @override
  String notificationsDomainsCount(int count) {
    return '$count groups';
  }

  @override
  String notificationsFrom(String actor) {
    return 'from $actor';
  }

  @override
  String get lifeTimelineModePersonal => 'Personal';

  @override
  String get lifeTimelineModeGroup => 'Group';

  @override
  String get lifeTimelineHints => 'Context hints';

  @override
  String get lifeTimelineParticipants => 'Participants';

  @override
  String get lifeTimelineNoHints => 'No hints from the engine';

  @override
  String get lifeTimelineEnergy => 'Energy';

  @override
  String get lifeTimelineMood => 'Mood';

  @override
  String get notificationsChannelName => 'Events';

  @override
  String get notificationsOpenAction => 'Open';

  @override
  String pushTaskAssignedBody(String actor) {
    return '$actor: assigned a task';
  }

  @override
  String get pushTaskAssignedNoActor => 'You have been assigned a task';

  @override
  String pushTaskCompletedBody(String actor) {
    return '$actor: completed a task';
  }

  @override
  String get pushTaskCompletedNoActor => 'Task completed';

  @override
  String pushTaskUncompletedBody(String actor) {
    return '$actor: reopened a task';
  }

  @override
  String get pushTaskUncompletedNoActor => 'Task reopened';

  @override
  String get syncBlockedAuthTitle => 'Changes are not syncing';

  @override
  String get syncBlockedAuthBody =>
      'Saved on this device only: sign-in to the remote storage failed. Sign out and sign in again with the correct secret.';

  @override
  String get syncBlockedSchemaBody =>
      'The storage was updated by a newer app version. Update the app — your changes are saved on this device and will sync after the update.';

  @override
  String get syncBlockedDismiss => 'Dismiss';

  @override
  String get syncActivitySyncing => 'Syncing…';

  @override
  String get syncActivityOffline =>
      'Offline — changes are saved on this device';

  @override
  String get syncActivityDeferred => 'Sync deferred';

  @override
  String get syncActivityError => 'Sync error';

  @override
  String get taskNotConfirmedTooltip =>
      'Change not confirmed by the server yet';

  @override
  String get acquaintanceQrFillProfile =>
      'Fill in your name in the profile to show your acquaintance QR code';

  @override
  String get settingsPageName => 'Settings';

  @override
  String get settingsSectionTheme => 'Theme';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get themeSystem => 'System';

  @override
  String get settingsSectionLanguage => 'Language';

  @override
  String get languageSystem => 'System';

  @override
  String get languageRussian => 'Русский';

  @override
  String get languageEnglish => 'English';

  @override
  String get settingsSectionStorages => 'Remote storages';

  @override
  String get settingsStoragesEmpty =>
      'No remote storages yet — they are connected at sign-in';

  @override
  String get settingsStorageDisabled => 'disabled';

  @override
  String get settingsSectionAbout => 'About';

  @override
  String get settingsAboutApp => 'App';

  @override
  String get settingsAboutVersion => 'Version';

  @override
  String get settingsAboutBuild => 'Build';

  @override
  String get captureCoreLabel => 'Capture a thought';

  @override
  String get captureHoldHint => 'Hold to record';

  @override
  String get textCaptureTitle => 'New thought';

  @override
  String get textCaptureHint => 'Your thought…';

  @override
  String get textCaptureSave => 'Save';

  @override
  String get captureMarkerBranch => 'Branch';

  @override
  String get captureMarkerImportant => 'Important';

  @override
  String get captureMarkerQuestion => 'Question';

  @override
  String get captureRecordingStarted => 'Recording started';

  @override
  String captureSavedAnnouncement(String time) {
    return 'Thought saved, $time';
  }

  @override
  String get captureSavedTitle => 'Thought saved';

  @override
  String captureMarkersCount(int count) {
    return '$count markers';
  }

  @override
  String get captureOpenWorkshop => 'Open Workshop';

  @override
  String get captureErrorMicDenied => 'Microphone permission needed';

  @override
  String get captureErrorMicStart => 'Could not start recording';

  @override
  String get captureErrorRecording => 'Recording failed';

  @override
  String get navTabWorkshop => 'Workshop';

  @override
  String get workshopTitle => 'Workshop';

  @override
  String get workshopEmpty =>
      'No thoughts yet — hold the button in the center of the bottom bar';

  @override
  String get workshopInboxSection => 'Unsorted';

  @override
  String get workshopArchiveSection => 'Archive';

  @override
  String workshopInboxCard(int count) {
    return 'Unsorted thoughts · $count';
  }

  @override
  String workshopAudioBudget(int count, String size) {
    return 'Audio: $count files · $size';
  }

  @override
  String get workshopPlaying => 'Playing';

  @override
  String get workshopPlayA11y => 'Play';

  @override
  String get workshopSourceUnavailable =>
      'Source unavailable: on the web audio lives until the tab reloads';

  @override
  String get workshopArchiveAction => 'Archive';

  @override
  String get workshopUnarchiveAction => 'Back to unsorted';

  @override
  String get workshopDeleteAction => 'Delete';

  @override
  String get thoughtStatusRecording => 'Recording';

  @override
  String get thoughtStatusWaiting => 'Waiting for transcription';

  @override
  String get thoughtStatusTranscribed => 'Transcribed';

  @override
  String get thoughtStatusClassified => 'Ready to sort';

  @override
  String get thoughtStatusScheduled => 'Scheduled';

  @override
  String get thoughtStatusArchived => 'Archived';

  @override
  String get thoughtStatusFailed => 'Not recorded';

  @override
  String get thoughtEndReasonCall => 'Interrupted by a call';

  @override
  String get thoughtEndReasonBackground => 'Interrupted by backgrounding';

  @override
  String get thoughtEndReasonCrash => 'Interrupted by a crash';

  @override
  String get thoughtEndReasonLimit => 'Recording limit reached';

  @override
  String get thoughtEndReasonError => 'Recording error';

  @override
  String get thoughtEndReasonLost => 'Source lost';

  @override
  String get personalDomainTitle => 'Personal';

  @override
  String workshopSizeKb(int n) {
    return '$n KB';
  }

  @override
  String workshopSizeMb(String n) {
    return '$n MB';
  }

  @override
  String get settingsSectionMesh => 'Local network';

  @override
  String get settingsMeshOpen => 'Devices and pairing';

  @override
  String get meshPageTitle => 'Local network sharing';

  @override
  String get meshEnabledLabel => 'Share over local network';

  @override
  String get meshEnabledHint =>
      'Delivers changes directly between your paired devices on the same Wi-Fi. The cloud still stores everything as before.';

  @override
  String get meshDeviceLabel => 'This device';

  @override
  String get meshBeaconHealthy => 'Beacon: working';

  @override
  String get meshBeaconSendError =>
      'Beacon: the network blocks discovery — pairing by QR code still works';

  @override
  String get meshPairingSection => 'Pair a device';

  @override
  String get meshPairingHint =>
      'Show this devices code and scan it with the other device, or paste the other devices code below.';

  @override
  String get meshShowQr => 'Show my code';

  @override
  String get meshScanQr => 'Scan code';

  @override
  String get meshPayloadHint => 'Code from the other device';

  @override
  String get meshConnectButton => 'Pair';

  @override
  String get meshQrDialogTitle => 'Pairing code';

  @override
  String get meshQrDialogHint => 'Scan this code with the other device.';

  @override
  String get meshQrDialogUnavailable =>
      'Mesh is off — turn it on to show the code';

  @override
  String get meshPairingWaiting =>
      'Waiting for confirmation on the other device…';

  @override
  String meshPairingSuccess(String name) {
    return 'Paired with $name';
  }

  @override
  String get meshPairingFailed => 'Pairing failed';

  @override
  String get meshIncomingTitle => 'Pairing request';

  @override
  String meshIncomingText(String name) {
    return 'Device “$name” wants to pair with this device over the local network.';
  }

  @override
  String get meshApprove => 'Confirm';

  @override
  String get meshReject => 'Decline';

  @override
  String get meshPeersSection => 'Paired devices';

  @override
  String get meshNoPeers => 'No paired devices yet';

  @override
  String get meshPeerConnected => 'connected';

  @override
  String get meshPeerOffline => 'offline';

  @override
  String get meshUnpair => 'Forget';

  @override
  String get meshUnpairConfirmTitle => 'Forget this device?';

  @override
  String meshUnpairConfirmText(String name) {
    return '$name will no longer receive changes from this device. Forget it on the other device too.';
  }
}
