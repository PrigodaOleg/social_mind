import 'package:kinnee/repository/repository.dart';
import 'package:flutter/material.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import '../widgets/home_storage_picker.dart';

/// Экран логина существующего пользователя.
///
/// При вводе ID (до нажатия кнопки логина) из локального хранилища
/// подтягиваются настройки этого пользователя (remote storages, креды).
/// Пользователь выбирает «домашнее» хранилище ([HomeStoragePicker],
/// шаг 40 v1, D8): по умолчанию RTDB; выбор включается в настройках логина
/// ([Repository.selectLoginHomeStorage]) и помнится устройством после
/// успешного входа. Легаси-записи прочих типов не трогаются (D5).
/// Настройки разных пользователей хранятся раздельно (per-user box
/// в локальном хранилище).
///
/// Шаг 52: если у устройства есть прежний локальный пользователь с данными
/// (например, временный «Попробовать»), предлагается слияние его кластеров
/// (домены/списки задач) в кластер вошедшего ([Repository.mergeLocalUserData]).
/// Выбор «дома» тихой модалки применяется к создаваемому пользователю
/// ([LoginStorageDraft.applyTo]); для входящего существующего
/// пользователя свой сохраненный выбор сильнее (легаси-настройки не
/// принуждаются - включение хранилища без учётки роняет вход, урок #117).
class LoginUserExistingPage extends StatefulWidget {
  static const routeName = '/login_user_existing';
  final Repository repository;
  const LoginUserExistingPage(this.repository, {super.key});

  @override
  State<StatefulWidget> createState() => _LoginUserExistingPageState();
}

class _LoginUserExistingPageState extends State<LoginUserExistingPage> {
  String? userId;
  String? secret;

  // Загруженные настройки remote_storages для введенного ID.
  Map<String, dynamic> storagesSettings = {};
  bool settingsLoaded = false;

  // Текущий «дом» по сохраненным настройкам: первый включенный
  // OFFERED-тип каталога. null - включенных offered-типов нет (легаси с
  // экзотическими настройками - выбирает тапом).
  String? selectedHome;

  // Слияние данных прежнего локального пользователя (шаг 52).
  String? mergeFromUserId;
  bool mergeRequested = false;

  // Сообщение по исходу входа (шаг 40, D8): молчаливых путей нет - каждый
  // отказ ([LoginOutcome]) показывает подпись; null - ошибки нет.
  String? loginError;

  /// Текущий «дом» по карте remote_storages [storages]: первый включенный
  /// OFFERED-тип каталога. null - включенных offered-типов нет (легаси с
  /// экзотическими настройками - выбирает тапом).
  ///
  /// ВАЖНО: isRemoteStorageEnabled ждет ПОЛНЫЕ настройки пользователя
  /// (loginSettings), а не карту remote_storages.
  String? _currentHome(Map<String, dynamic> storages) {
    for (final info in widget.repository.homeStorageChoices) {
      if (!info.offered) continue;
      if (storages.containsKey(info.type) &&
          Repository.isRemoteStorageEnabled(
            widget.repository.loginSettings ?? const <String, dynamic>{},
            info.type,
          )) {
        return info.type;
      }
    }
    return null;
  }

  /// Прежний локальный пользователь устройства с данными для слияния:
  /// последний вошедший (myId читает.getUserId() локального хранилища),
  /// отличный от вводимого, с User-моделью в локальном хранилище.
  String? _mergeablePreviousUser() {
    final previous = widget.repository.myId;
    if (previous == null || previous.isEmpty) return null;
    if (previous == userId) return null;
    return _isMergeable(previous) ? previous : null;
  }

  bool _isMergeable(String id) {
    final from = widget.repository.localStorage.getItem(id: id);
    if (from is! User) return false;
    if (from.domainsIds.isNotEmpty) return true;
    return from.children.values.any((t) => t == (TaskList).toString());
  }

  Future<void> _onIdChanged(String value) async {
    userId = value;
    if (userId == null || userId!.isEmpty) {
      setState(() {
        settingsLoaded = false;
        storagesSettings = {};
        selectedHome = null;
        mergeFromUserId = null;
        mergeRequested = false;
      });
      return;
    }
    // Подтягиваем настройки пользователя из локального хранилища еще до логина.
    widget.repository.loadUserSettings(userId!);
    setState(() {
      settingsLoaded = true;
      storagesSettings = Map<String, dynamic>.from(
        widget.repository.loginSettings?.getDeep('remote_storages', defaultValue: {}) as Map? ?? {},
      );
      selectedHome = _currentHome(storagesSettings);
      mergeFromUserId = _mergeablePreviousUser();
      if (mergeFromUserId == null) mergeRequested = false;
    });
  }

  Future<void> _selectHome(String type) async {
    if (userId == null || userId!.isEmpty) return;
    final ok = await widget.repository.selectLoginHomeStorage(userId!, type);
    if (!ok) return;
    setState(() => selectedHome = type);
  }

  Future<void> _tryLogin() async {
    if (userId?.isEmpty ?? true) return;
    if (secret?.isEmpty ?? true) return;
    final l = AppLocalizations.of(context);
    // Выбранный на экране «дом» определяет классификацию исхода (шаг 40,
    // D8): до выбора - дефолтный тип каталога.
    final attempt = await widget.repository.attemptLogin(
      userId!,
      secret!,
      homeStorageKey: selectedHome ?? Repository.defaultHomeStorageType,
    );
    if (!mounted) return;
    switch (attempt.outcome) {
      case LoginOutcome.success:
        Navigator.of(context).pop((
          user: attempt.user!,
          mergeFromUserId: mergeRequested ? mergeFromUserId : null,
        ));
        return;
      case LoginOutcome.invalidCredentials:
        loginError = l.loginErrorInvalidCredentials;
      case LoginOutcome.storageUnavailable:
        loginError = l.loginErrorStorageUnavailable;
      case LoginOutcome.storageNotConfigured:
        loginError = l.loginErrorStorageNotConfigured;
    }
    alphaLog('login.failed', id: userId, status: attempt.outcome.name);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
            24, 32, 24, 32 + MediaQuery.of(context).padding.bottom),
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l.loginExistingUserActionLabel,
                style: TextStyle(
                  color: TimelinePalette.of(Theme.of(context).brightness)
                      .textSecondary,
                  fontSize: 14,
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: UiKeys.loginExistingIdField,
              autofocus: true,
              decoration: InputDecoration(
                hintText: l.loginPutIdHintText,
                labelText: 'ID',
              ),
              onChanged: (value) {
                if (loginError != null) setState(() => loginError = null);
                _onIdChanged(value);
              },
              onSubmitted: (_) => _tryLogin(),
            ),
            const SizedBox(height: 12),
            TextField(
              key: UiKeys.loginExistingSecretField,
              decoration: InputDecoration(
                hintText: l.loginPutIdHintText,
                labelText: 'Secret',
              ),
              onChanged: (value) {
                if (loginError != null) setState(() => loginError = null);
                secret = value;
              },
              onSubmitted: (_) => _tryLogin(),
            ),
            // Слияние данных прежнего локального пользователя (шаг 52):
            // кластеры временного переродительяются в кластер вошедшего.
            if (mergeFromUserId != null) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                key: UiKeys.loginExistingMergeSwitch,
                dense: true,
                value: mergeRequested,
                onChanged: (value) => setState(() => mergeRequested = value),
                title: Text(l.loginMergeDataLabel),
                subtitle: Text(l.loginMergeDataHint),
              ),
            ],
            // Выбор «дома» (шаг 40 v1): RTDB по умолчанию; Appwrite/Supabase
            // показываются недействующими, Firestore не предлагается.
            if (settingsLoaded) ...[
              const Divider(),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l.loginHomeStorageLabel,
                  style: TextStyle(
                    color: TimelinePalette.of(Theme.of(context).brightness)
                        .textSecondary,
                    fontSize: 14,
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l.loginHomeStorageHint,
                  style: TextStyle(
                    color: TimelinePalette.of(Theme.of(context).brightness)
                        .textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              HomeStoragePicker(
                repository: widget.repository,
                selectedType: selectedHome,
                onSelect: (type) => _selectHome(type),
                instanceOf: (type) => widget.repository.loginSettings
                    ?.getDeep('remote_storages.$type.instance')
                    ?.toString(),
              ),
              const Divider(),
            ],
            // Исход входа (шаг 40, D8): молчаливых путей нет - каждый
            // отказ показывает сообщение.
            if (loginError != null) ...[
              const SizedBox(height: 12),
              Text(
                loginError!,
                key: const Key('loginErrorText'),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 14,
                ),
              ),
            ],
            Row(
              children: [
                const BackButton(),
                const SizedBox(width: 8),
                // Кнопка занимает остаток ширины: на узком экране (360 dp)
                // длинная подпись переполняла Row на 12 px (Patrol на AYYA
                // T1 считает ошибку переполнения падением теста).
                Expanded(
                  child: FilledButton.icon(
                    key: UiKeys.loginExistingSubmitButton,
                    onPressed: _tryLogin,
                    icon: const Icon(Icons.check),
                    label: Text(
                      l.loginExistingUserButtonText,
                      textAlign: TextAlign.center,
                      softWrap: true,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
