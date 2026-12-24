import 'package:kinnee/repository/repository.dart';
import 'package:flutter/material.dart';

import '../ui.dart';

/// Экран логина существующего пользователя.
///
/// При вводе ID (до нажатия кнопки логина) из локального хранилища
/// подтягиваются настройки этого пользователя (remote storages, креды).
/// Пользователь может подключить/отключить удаленные хранилища -
/// только из [Repository.knownRemoteStorageTypes]. Настройки разных
/// пользователей хранятся раздельно (per-user box в локальном хранилище).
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

  // Форма добавления своего хранилища.
  String? newStorageType;
  final instanceController = TextEditingController();
  final anonKeyController = TextEditingController();

  @override
  void dispose() {
    instanceController.dispose();
    anonKeyController.dispose();
    super.dispose();
  }

  Future<void> _onIdChanged(String value) async {
    userId = value;
    if (userId == null || userId!.isEmpty) {
      setState(() {
        settingsLoaded = false;
        storagesSettings = {};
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
    });
  }

  Future<void> _refreshStorages() {
    final settings = widget.repository.loginSettings;
    setState(() {
      storagesSettings = settings == null
          ? {}
          : Map<String, dynamic>.from(
              settings.getDeep('remote_storages', defaultValue: {}) as Map,
            );
    });
    return Future.value();
  }

  Future<void> _addStorage() async {
    if (userId == null || userId!.isEmpty) return;
    final type = newStorageType;
    if (type == null) return;
    final ok = await widget.repository.addLoginRemoteStorage(
      userId!,
      type,
      instance: instanceController.text.isEmpty ? null : instanceController.text,
      anonKey: anonKeyController.text.isEmpty ? null : anonKeyController.text,
    );
    if (!ok) return;
    newStorageType = null;
    instanceController.clear();
    anonKeyController.clear();
    await _refreshStorages();
  }

  Future<void> _removeStorage(String storageKey) async {
    if (userId == null || userId!.isEmpty) return;
    await widget.repository.removeLoginRemoteStorage(userId!, storageKey);
    await _refreshStorages();
  }

  Future<void> _toggleStorage(String storageKey, bool enabled) async {
    if (userId == null || userId!.isEmpty) return;
    await widget.repository.setLoginRemoteStorageEnabled(
      userId!,
      storageKey,
      enabled: enabled,
    );
    await _refreshStorages();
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
    final knownTypes = widget.repository.knownRemoteStorageTypes;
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
            // Настройки remote storages пользователя (подтянуты из локального
            // хранилища по введенному ID, до нажатия кнопки логина).
            // Чекбокс строки - использовать ли хранилище (enabled): креды
            // сохраняются, но отключенное хранилище не синхронизируется.
            if (settingsLoaded) ...[
              const Divider(),
              for (final entry in storagesSettings.entries)
                () {
                  final storageKey = entry.key;
                  // ВАЖНО: isRemoteStorageEnabled ждет ПОЛНЫЕ настройки
                  // пользователя (loginSettings), а не карту remote_storages -
                  // storagesSettings здесь уже является вложенной картой.
                  final enabled = Repository.isRemoteStorageEnabled(
                    widget.repository.loginSettings ??
                        const <String, dynamic>{},
                    storageKey,
                  );
                  final instance =
                      (entry.value is Map ? entry.value['instance'] : null)
                          ?.toString() ??
                      '-';
                  return CheckboxListTile(
                    value: enabled,
                    onChanged: (value) =>
                        _toggleStorage(storageKey, value ?? false),
                    title: Text(storageKey),
                    subtitle: Text(
                      enabled
                          ? instance
                          : '$instance (${l.loginStorageDisabled})',
                    ),
                    secondary: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _removeStorage(storageKey),
                    ),
                  );
                }(),
              DropdownButton<String>(
                hint: Text(l.loginAddStorageHintText),
                value: newStorageType,
                items: knownTypes
                    .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                    .toList(),
                onChanged: (value) => setState(() => newStorageType = value),
              ),
              if (newStorageType != null) ...[
                TextField(
                  controller: instanceController,
                  decoration: const InputDecoration(labelText: 'Instance'),
                ),
                TextField(
                  controller: anonKeyController,
                  decoration: const InputDecoration(labelText: 'Anon key'),
                ),
                IconButton(
                  icon: const Icon(Icons.add),
                  onPressed: _addStorage,
                ),
              ],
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
