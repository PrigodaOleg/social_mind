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

  /// Текущий «дом» по загруженным настройкам (см. [storagesSettings]).
  ///
  /// Не-offered типы (недействующие в v1) «домом» быть не могут: легаси с
  /// включенным, например, Appwrite и выключенным RTDB показывают «ничего
  /// не выбрано», а не выбор на погашенной строке.
  ///
  /// ВАЖНО: isRemoteStorageEnabled ждет ПОЛНЫЕ настройки пользователя
  /// (loginSettings), а не карту remote_storages - storagesSettings здесь
  /// уже является вложенной картой.
  String? _currentHome() {
    for (final info in widget.repository.homeStorageChoices) {
      if (!info.offered) continue;
      if (storagesSettings.containsKey(info.type) &&
          Repository.isRemoteStorageEnabled(
            widget.repository.loginSettings ?? const <String, dynamic>{},
            info.type,
          )) {
        return info.type;
      }
    }
    return null;
  }

  Future<void> _onIdChanged(String value) async {
    userId = value;
    if (userId == null || userId!.isEmpty) {
      setState(() {
        settingsLoaded = false;
        storagesSettings = {};
        selectedHome = null;
      });
      return;
    }
    // Подтягиваем настройки пользователя из локального хранилища еще до логина.
    final settings = widget.repository.loadUserSettings(userId!);
    setState(() {
      settingsLoaded = true;
      storagesSettings = Map<String, dynamic>.from(
        settings.getDeep('remote_storages', defaultValue: {}) as Map,
      );
      selectedHome = _currentHome();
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
    if (await widget.repository.tryLogin(userId!, secret!)) {
      User? tryingUser = await widget.repository.getModelNow<User>(userId!);
      if (tryingUser != null && mounted) {
        Navigator.of(context).pop(tryingUser);
      }
    } else {
      print('login $userId failed');
    }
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
              onChanged: _onIdChanged,
              onSubmitted: (_) => _tryLogin(),
            ),
            const SizedBox(height: 12),
            TextField(
              key: UiKeys.loginExistingSecretField,
              decoration: InputDecoration(
                hintText: l.loginPutIdHintText,
                labelText: 'Secret',
              ),
              onChanged: (value) => secret = value,
              onSubmitted: (_) => _tryLogin(),
            ),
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
            Row(
              children: [
                const BackButton(),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: UiKeys.loginExistingSubmitButton,
                  onPressed: _tryLogin,
                  icon: const Icon(Icons.check),
                  label: Text(l.loginExistingUserButtonText),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
