// Страница настроек приложения (шаг 43): тема (светлая/тёмная/системная),
// язык интерфейса, обзор подключённых удалённых хранилищ, «О приложении»
// (версия/метка сборки).
//
// Стиль — секции-карточки с тонкой рамкой (как «Сводка», шаг 32-PR2),
// без теней и сиреневой тонировки Material. Тема и язык применяются
// через MaterialApp (app.dart) и живут в OperationalBox локального
// хранилища (per-device, не синхронизируются — app_preferences.dart).
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';

import '../theme/app_preferences.dart';
import '../ui.dart';
import '../../repository/repository.dart';
import '../../repository/repository/diagnostics.dart';

/// Версия приложения и метка сборки: прокидываются --dart-define при
/// сборке (Makefile разворачивает build.env в dart-defines; ферма
/// передаёт APP_VERSION/BUILD_HASH). Умолчания — локальная dev-сборка
/// без метки.
const String appBuildVersion =
    String.fromEnvironment('APP_VERSION', defaultValue: 'dev');
const String appBuildLabel = String.fromEnvironment('BUILD_HASH');

class SettingsPage extends StatelessWidget {
  static const routeName = '/settings';

  // Якоря тестов (шаг 43).
  static const themeSectionKey = Key('settingsTheme');
  static const languageSectionKey = Key('settingsLanguage');
  static const storagesSectionKey = Key('settingsStorages');
  static const aboutSectionKey = Key('settingsAbout');

  const SettingsPage(this.repository, {super.key});
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final sectionTitleStyle = TextStyle(
      color: palette.textSecondary,
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
    );
    return Scaffold(
      appBar: AppBar(title: Text(l.settingsPageName)),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 24 + MediaQuery.of(context).padding.bottom),
        children: [
          Text(l.settingsSectionTheme, style: sectionTitleStyle),
          const SizedBox(height: 8),
          _ThemeSection(repository: repository),
          const SizedBox(height: 16),
          Text(l.settingsSectionLanguage, style: sectionTitleStyle),
          const SizedBox(height: 8),
          _LanguageSection(repository: repository),
          const SizedBox(height: 16),
          _StoragesSection(repository: repository),
          const SizedBox(height: 16),
          _MeshSection(repository: repository),
          const SizedBox(height: 16),
          _DiagnosticsSection(repository: repository),
          const SizedBox(height: 16),
          _AboutSection(titleStyle: sectionTitleStyle),
        ],
      ),
    );
  }
}

/// Карточка секции с тонкой рамкой (стиль «Сводки», без теней).
class _SectionCard extends StatelessWidget {
  const _SectionCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: child,
    );
  }
}

/// Секция «Тема»: применяется сразу (MaterialApp.themeMode через
/// ValueNotifier в app.dart) и персистится в OperationalBox.
class _ThemeSection extends StatelessWidget {
  const _ThemeSection({required this.repository});

  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return _SectionCard(
      key: SettingsPage.themeSectionKey,
      child: ValueListenableBuilder<ThemeMode>(
        valueListenable: AppPreferences.themeMode,
        builder: (context, mode, _) => SegmentedButton<ThemeMode>(
          // Без иконок: три подписи и так широки для узкого экрана
          // (грабли AGENTS про переполнение Row кириллицей).
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
                value: ThemeMode.light, label: Text(l.themeLight)),
            ButtonSegment(
                value: ThemeMode.dark, label: Text(l.themeDark)),
            ButtonSegment(
                value: ThemeMode.system, label: Text(l.themeSystem)),
          ],
          selected: {mode},
          onSelectionChanged: (selection) => AppPreferences.setThemeMode(
            repository.localStorage,
            selection.first,
          ),
        ),
      ),
    );
  }
}

/// Секция «Язык»: per-device, null = как в системе.
class _LanguageSection extends StatelessWidget {
  const _LanguageSection({required this.repository});

  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return _SectionCard(
      key: SettingsPage.languageSectionKey,
      child: ValueListenableBuilder<Locale?>(
        valueListenable: AppPreferences.locale,
        builder: (context, locale, _) => SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: 'system', label: Text(l.languageSystem)),
            ButtonSegment(value: 'ru', label: Text(l.languageRussian)),
            ButtonSegment(value: 'en', label: Text(l.languageEnglish)),
          ],
          selected: {AppPreferences.encodeLocale(locale)},
          onSelectionChanged: (selection) => AppPreferences.setLocale(
            repository.localStorage,
            AppPreferences.parseLocale(selection.first),
          ),
        ),
      ),
    );
  }
}

/// Секция «Удалённые хранилища»: обзор подключений текущего пользователя
/// (какие хранилища синхронизируются). Переключение на лету требует
/// переинициализации транспортов — управление остаётся на экране входа;
/// здесь только просмотр (решение шага 43 — в отчёте).
class _StoragesSection extends StatelessWidget {
  const _StoragesSection({required this.repository});

  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    // me бросает StateError без пользователя (вход не выполнен) — секция
    // про подключения пользователя, без пользователя её нет. me берётся
    // в момент использования (грабли AGENTS).
    Map<String, dynamic> storages = {};
    User? me;
    if (repository.myId != null) {
      try {
        me = repository.me;
        storages = Map<String, dynamic>.from(
          me.settings.getDeep('remote_storages', defaultValue: {}) as Map,
        );
      } on StateError {
        // Документированный контракт me: пользователь не найден локально —
        // секция честно показывает пустое состояние. Прочие ошибки не
        // глотаются (падение видно в тестах/логах, а не «навсегда пусто»).
        storages = {};
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.settingsSectionStorages,
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 8),
        _SectionCard(
          key: SettingsPage.storagesSectionKey,
          child: storages.isEmpty
              ? _InfoRow(label: l.settingsStoragesEmpty, value: '')
              : Column(
                  children: [
                    for (final entry in storages.entries)
                      _storageRow(context, me, entry),
                  ],
                ),
        ),
      ],
    );
  }

  /// Строка одного хранилища: инстанс, у выключенного — пометка.
  Widget _storageRow(
    BuildContext context,
    User? me,
    MapEntry<String, dynamic> entry,
  ) {
    final l = AppLocalizations.of(context);
    // ВАЖНО: isRemoteStorageEnabled ждёт ПОЛНЫЕ настройки пользователя,
    // а не карту remote_storages (как на экране входа).
    final enabled = me == null
        ? false
        : Repository.isRemoteStorageEnabled(me.settings, entry.key);
    final instance =
        (entry.value is Map ? entry.value['instance'] : null)?.toString() ??
            '-';
    return _InfoRow(
      label: entry.key,
      value: enabled ? instance : '$instance · ${l.settingsStorageDisabled}',
    );
  }
}

/// Секция «Локальная сеть» (шаг 51): вход на страницу mesh (включение
/// обмена, сопряжение по QR, список сопряжённых устройств, health маяка).
class _MeshSection extends StatelessWidget {
  const _MeshSection({required this.repository});

  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.settingsSectionMesh,
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 8),
        _SectionCard(
          child: Material(
            type: MaterialType.transparency,
            // Material-обёртка: фон карточки (DecoratedBox) глушит чернила
            // ListTile - фреймворк требует Material под ним.
            child: ListTile(
              key: UiKeys.meshSettingsTile,
              leading: const Icon(Icons.lan_outlined),
              title: Text(l.settingsMeshOpen),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).pushNamed(MeshPage.routeName),
            ),
          ),
        ),
      ],
    );
  }
}

/// Секция «Диагностика» (PR-C RFC #010): выгрузка ZIP без личных данных
/// в Application Support + share-шторка. Сбор данных — diagnostics.dart.
class _DiagnosticsSection extends StatelessWidget {
  const _DiagnosticsSection({required this.repository});

  final Repository repository;

  static const exportButtonKey = Key('settingsExportDiagnostics');

  Future<void> _export(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await writeDiagnosticsZip(repository);
      messenger.showSnackBar(
        SnackBar(content: Text(l.settingsExportDiagnosticsSaved(file.path))),
      );
      await Share.shareXFiles([XFile(file.path)]);
    } catch (_) {
      // Диагностика не должна ронять настройки: код исхода — только в snackbar.
      messenger.showSnackBar(
        SnackBar(content: Text(l.settingsExportDiagnosticsFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.settingsSectionDiagnostics,
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 8),
        _SectionCard(
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                ListTile(
                  key: exportButtonKey,
                  leading: const Icon(Icons.bug_report_outlined),
                  title: Text(l.settingsExportDiagnostics),
                  subtitle: Text(
                    l.settingsExportDiagnosticsHint,
                    style: TextStyle(
                        color: palette.textSecondary, fontSize: 12),
                  ),
                  onTap: () => _export(context),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Секция «О приложении»: версия и метка сборки (dart-define; ферма
/// сверяет сборки по метке хэша). Нет метки — прочерк: сборка без
/// BUILD_HASH (локальный дебаг).
class _AboutSection extends StatelessWidget {
  const _AboutSection({required this.titleStyle});

  final TextStyle titleStyle;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.settingsSectionAbout, style: titleStyle),
        const SizedBox(height: 8),
        _SectionCard(
          key: SettingsPage.aboutSectionKey,
          child: Column(
            children: [
              _InfoRow(
                label: l.settingsAboutApp,
                value: l.applicationTitle,
              ),
              _AppVersionRow(label: l.settingsAboutVersion),
              _InfoRow(
                label: l.settingsAboutBuild,
                value: appBuildLabel.isEmpty ? '—' : appBuildLabel,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Строка «Версия»: versionName сборки ([PackageInfo.version] — pubspec /
/// --build-name, тот же источник, что видят системные настройки и витрины).
/// Раньше строка брала только dart-define APP_VERSION, который в сборках
/// без него (локальный flutter run) не заполняется — «Версия» показывала
/// 'dev' вместо настоящей версии. Умолчание до загрузки и фолбэк при
/// недоступности плагина (widget-тесты, web до первой сборки) — dart-define
/// APP_VERSION (ферма передаёт), крайний фолбэк — 'dev'.
class _AppVersionRow extends StatefulWidget {
  const _AppVersionRow({required this.label});

  final String label;

  @override
  State<_AppVersionRow> createState() => _AppVersionRowState();
}

class _AppVersionRowState extends State<_AppVersionRow> {
  String _version = appBuildVersion;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final PackageInfo info;
    try {
      info = await PackageInfo.fromPlatform();
    } catch (_) {
      // Плагин недоступен (widget-тесты, неинициализированный движок) —
      // остаётся dart-define APP_VERSION ('dev' без него).
      return;
    }
    if (!mounted) return;
    final version = info.version.trim();
    if (version.isNotEmpty && version != _version) {
      setState(() => _version = version);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _InfoRow(label: widget.label, value: _version);
  }
}

/// Строка «подпись — значение»: в стиле строк «Сводки», без теней.
class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (value.isNotEmpty)
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(color: palette.textSecondary, fontSize: 13),
              ),
            ),
        ],
      ),
    );
  }
}
