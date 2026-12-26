import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import '../widgets/home_storage_picker.dart';
import 'login_storage_draft.dart';
import 'package:kinnee/repository/repository.dart';

/// Тихая модалка хранилищ листа входа (шаг 52).
///
/// Открывается незаметной кнопкой в углу листа и не мешает быстрым
/// действиям. Три секции:
///  (а) «где хранить дом» - выбор транспорта-дома ([HomeStoragePicker],
///      каталог [Repository.homeStorageCatalog]: RTDB дефолт; Appwrite и
///      Supabase недействующие с подписью - шаг 40 v1);
///  (б) «используемые хранилища» - тумблеры каталога: «дом» обязан быть
///      включен (v1: RTDB - единственный действующий транспорт, тумблер
///      закреплен), недействующие типы погашены с той же подписью, что и
///      в пикере;
///  (в) «данные подключения» - endpoint/project/key выбранного «дома»
///      (инстанс и anon key, как в шаге 40 v1/#169); сохраняются в черновике
///      выбора ([LoginStorageDraft.setConfig]).
///
/// Изменения применяются сразу (модалка «тихая» - без кнопки сохранения):
/// выбранный «дом» применяется к создаваемому пользователю
/// ([LoginStorageDraft.applyTo]); для входящего существующего пользователя
/// свой сохраненный выбор сильнее (см. LoginUserExistingPage).
class LoginStorageModalPage extends StatefulWidget {
  static const routeName = '/login_storage_modal';
  final Repository repository;

  /// Черновик выбора хранилищ, который модалка редактирует.
  final LoginStorageDraft storageDraft;
  const LoginStorageModalPage(this.repository, this.storageDraft, {super.key});

  @override
  State<StatefulWidget> createState() => _LoginStorageModalPageState();
}

class _LoginStorageModalPageState extends State<LoginStorageModalPage> {
  // Креды секции (в): редактируемые копии значений подготовки логина.
  final _instanceControllers = <String, TextEditingController>{};
  final _keyControllers = <String, TextEditingController>{};

  TextEditingController _instanceOf(String type) {
    return _instanceControllers.putIfAbsent(
      type,
      () => TextEditingController(
        text: widget.storageDraft.configOf(type)?['instance'] ??
            Repository.homeDefaultInstances[type] ??
            '',
      ),
    );
  }

  TextEditingController _keyOf(String type) {
    return _keyControllers.putIfAbsent(
      type,
      () => TextEditingController(
        text: widget.storageDraft.configOf(type)?['anon_key'] ?? '',
      ),
    );
  }

  @override
  void dispose() {
    for (final c in _instanceControllers.values) {
      c.dispose();
    }
    for (final c in _keyControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _selectHome(String type) {
    setState(() => widget.storageDraft.selectHome(type));
  }

  void _saveConfig(String type) {
    // Живое сохранение при вводе: черновик - память экрана входа,
    // применится к создаваемому пользователю.
    widget.storageDraft.setConfig(
      type,
      instance: _instanceControllers[type]?.text,
      anonKey: _keyControllers[type]?.text,
    );
    // Подзаголовок пикера показывает креды модалки - перестроить.
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final repository = widget.repository;
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final home = widget.storageDraft.homeType;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.loginStorageModalTitle,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l.loginStorageModalHint,
              style: TextStyle(color: palette.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 16),
            // (а) Где хранить дом.
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l.loginHomeStorageLabel,
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            HomeStoragePicker(
              repository: repository,
              selectedType: home,
              onSelect: _selectHome,
              // Подзаголовок offered-строки: креды модалки, иначе дефолт
              // каталога (как на экране создания пользователя).
              instanceOf: (type) =>
                  widget.storageDraft.configOf(type)?['instance'] ??
                  Repository.homeDefaultInstances[type],
            ),
            const Divider(),
            // (б) Используемые хранилища (тумблеры).
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l.loginStorageUsedLabel,
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final info in repository.homeStorageChoices)
              SwitchListTile(
                dense: true,
                // Включено = «дом» (v1: используемое хранилище нового
                // пользователя - его «дом», [applyHomeStorage] оставляет
                // в remote_storages только его).
                value: info.type == home,
                // «Дом» закреплен (снять нельзя, D4); недействующие типы
                // не включаются (D10). Действующий не-«дом» включается
                // тумблером - в v1 он же становится «домом».
                onChanged: (info.offered && info.type != home)
                    ? (_) => _selectHome(info.type)
                    : null,
                title: Text(
                  _storageName(l, info.type),
                  style: TextStyle(
                    color: info.offered
                        ? palette.textPrimary
                        : palette.textSecondary,
                  ),
                ),
                subtitle: info.offered
                    ? null
                    : Text(
                        '${l.loginStorageNotOffered} · ${l.loginStorageNoPushes}',
                      ),
              ),
            const Divider(),
            // (в) Данные подключения собственного хранилища (endpoint/
            // project/key) - для выбранного «дома», как в шаге 40 v1.
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l.loginStorageConnectionLabel,
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _instanceOf(home),
              decoration: InputDecoration(
                labelText: l.loginStorageInstanceLabel,
                hintText: Repository.homeDefaultInstances[home] ?? '',
              ),
              onChanged: (_) => _saveConfig(home),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _keyOf(home),
              decoration: InputDecoration(
                labelText: l.loginStorageKeyLabel,
              ),
              onChanged: (_) => _saveConfig(home),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonal(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l.loginStorageModalDone),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _storageName(AppLocalizations l, String type) {
    switch (type) {
      case 'FirebaseRealtimeDatabase':
        return l.loginStorageNameFirebase;
      case 'Appwrite':
        return l.loginStorageNameAppwrite;
      case 'Supabase':
        return l.loginStorageNameSupabase;
    }
    return type;
  }
}
