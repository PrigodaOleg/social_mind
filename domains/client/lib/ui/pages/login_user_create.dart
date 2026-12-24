import 'package:kinnee/repository/repository.dart';
import 'package:flutter/material.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';

/// Экран создания нового пользователя.
///
/// Кроме имени и секрета пользователь выбирает, какие удаленные хранилища
/// (из [Repository.knownRemoteStorageTypes]) использовать: выбранные
/// хранилища и их креды записываются в settings нового пользователя
/// и персистятся в его локальный per-user box при логине (asyncSetMe).
class CreateUserPage extends StatefulWidget {
  static const routeName = '/create_user';
  final Repository repository;
  const CreateUserPage(this.repository, {super.key});

  @override
  State<StatefulWidget> createState() => CreateUserPageState(repository);
}

class CreateUserPageState extends State<StatefulWidget> {
  final Repository repository;

  CreateUserPageState(this.repository);

  User? user;
  String? secret;

  // Форма добавления своего хранилища.
  String? newStorageType;
  final instanceController = TextEditingController();
  final anonKeyController = TextEditingController();

  Map<String, dynamic> get _storagesSettings =>
      user == null
          ? {}
          : Map<String, dynamic>.from(
              user!.settings.getDeep('remote_storages', defaultValue: {}) as Map,
            );

  @override
  void dispose() {
    instanceController.dispose();
    anonKeyController.dispose();
    super.dispose();
  }

  void _ensureUser(String name) {
    setState(() {
      user = name.isEmpty ? null : User(name: name);
    });
  }

  void _addStorage() {
    if (user == null) return;
    final type = newStorageType;
    if (type == null) return;
    // Подключать можно только известные хранилища.
    if (!repository.knownRemoteStorageTypes.contains(type)) return;
    setState(() {
      user!.settings.setDeep('remote_storages.$type', {
        if (instanceController.text.isNotEmpty) 'instance': instanceController.text,
        if (anonKeyController.text.isNotEmpty) 'anon_key': anonKeyController.text,
      });
      newStorageType = null;
      instanceController.clear();
      anonKeyController.clear();
    });
  }

  void _removeStorage(String storageKey) {
    if (user == null) return;
    setState(() {
      final storages = user!.settings.getDeep('remote_storages');
      if (storages is Map) storages.remove(storageKey);
    });
  }

  void _toggleStorage(String storageKey, bool enabled) {
    if (user == null) return;
    setState(() {
      user!.settings.setDeep(
        'remote_storages.$storageKey.enabled',
        enabled,
      );
    });
  }

  void _tryFinish() {
    if (user == null) return;
    if (secret == null) return;
    user!.secret = secret;
    Navigator.of(context).pop(user);
  }

  @override
  Widget build(BuildContext context) {
    final n = Navigator.of(context);
    final l = AppLocalizations.of(context);
    final knownTypes = repository.knownRemoteStorageTypes;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  user?.id ?? '-',
                  style: TextStyle(
                    color: TimelinePalette.of(Theme.of(context).brightness)
                        .textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: UiKeys.createUserNameField,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Please input your name',
                  labelText: 'Name'
                ),
                onSubmitted: (value) {
                  _ensureUser(value);
                  if (user != null && secret != null) _tryFinish();
                },
                onChanged: _ensureUser,
              ),
              const SizedBox(height: 12),
              TextField(
                key: UiKeys.createUserSecretField,
                decoration: const InputDecoration(
                  hintText: 'Please input your secret',
                  labelText: 'Secret'
                ),
                onSubmitted: (value) {
                  setState(() {
                    secret = value;
                  });
                  if (user != null && secret != null) _tryFinish();
                },
                onChanged: (value) {
                  setState(() {
                    secret = value;
                  });
                },
              ),
              // Выбор удаленных хранилищ нового пользователя (можно несколько).
              // Чекбокс строки - использовать ли хранилище (enabled): креды
              // сохраняются, но отключенное хранилище не синхронизируется.
              const Divider(),
              for (final entry in _storagesSettings.entries)
                () {
                  final storageKey = entry.key;
                  // ВАЖНО: isRemoteStorageEnabled ждет ПОЛНЫЕ настройки
                  // пользователя (user.settings), а не карту remote_storages -
                  // _storagesSettings здесь уже является вложенной картой.
                  final enabled = Repository.isRemoteStorageEnabled(
                    user!.settings,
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
              Row(
                children: [
                  BackButton(
                    onPressed: () => n.pop(),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: UiKeys.createUserFinishButton,
                    icon: const Icon(Icons.check),
                    onPressed: _tryFinish,
                    label: Text(l.loginNewUserButtonText),
                  ),
                ],
              ),
            ],
          ),
          ),
        ),
      )
    );
  }
}
