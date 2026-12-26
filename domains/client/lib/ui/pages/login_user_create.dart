import 'package:kinnee/repository/repository.dart';
import 'package:flutter/material.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import '../widgets/home_storage_picker.dart';
import 'login_storage_draft.dart';

/// Экран создания нового пользователя.
///
/// Кроме имени и секрета пользователь выбирает «домашнее» хранилище
/// ([HomeStoragePicker], шаг 40 v1): выбор применяется к модели сразу
/// ([Repository.applyHomeStorage]) - User.storageKey указывает на «дом»,
/// в remote_storages остается только он, учетка создается только в «доме»
/// (D2). Настройки и креды персистятся в локальный per-user box при логине
/// (asyncSetMe).
///
/// Шаг 52: стартовый выбор «дома» - черновик тихой модалки хранилищ листа
/// входа ([LoginStorageDraft]); в самой странице выбор можно изменить
/// (креды черновика сильнее дефолта каталога в подзаголовке пикера).
class CreateUserPage extends StatefulWidget {
  static const routeName = '/create_user';
  final Repository repository;

  /// Черновик выбора хранилищ (тихая модалка листа входа); null - дефолты
  /// каталога (страница открыта вне листа входа).
  final LoginStorageDraft? draft;
  const CreateUserPage(this.repository, {super.key, this.draft});

  @override
  State<StatefulWidget> createState() =>
      CreateUserPageState(repository, draft: draft);
}

class CreateUserPageState extends State<StatefulWidget> {
  final Repository repository;
  final LoginStorageDraft? draft;

  CreateUserPageState(this.repository, {this.draft});

  User? user;
  String? secret;

  /// Выбранный «дом» (черновик тихой модалки; в v1 недействующие типы
  /// пикер не дает выбрать).
  late String _selectedHome =
      draft?.homeType ?? Repository.defaultHomeStorageType;

  void _ensureUser(String name) {
    setState(() {
      user = name.isEmpty ? null : User(name: name);
      // Выбор «дома» применяется к модели сразу (D1-D2).
      if (user != null) Repository.applyHomeStorage(user!, _selectedHome);
    });
  }

  void _selectHome(String type) {
    setState(() {
      _selectedHome = type;
      if (user != null) Repository.applyHomeStorage(user!, type);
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
              // Выбор «дома» (шаг 40 v1): где будет жить кластер пользователя.
              // RTDB по умолчанию; Appwrite/Supabase показываются
              // недействующими, Firestore не предлагается.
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
                repository: repository,
                selectedType: _selectedHome,
                onSelect: _selectHome,
                // Креды черновика модалки сильнее дефолта каталога.
                instanceOf: (type) => draft?.configOf(type)?['instance'] ?? Repository.homeDefaultInstances[type],
              ),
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
