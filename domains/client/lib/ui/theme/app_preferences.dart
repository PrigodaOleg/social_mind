/// Персональные настройки устройства (шаг 43): тема и язык интерфейса.
///
/// Это per-device настройки: они живут в OperationalBox локального
/// хранилища и НЕ синхронизируются (тема и язык — свойство устройства,
/// а не пользователя; у пары на общем домене могут быть разные темы).
/// Применяются в MaterialApp (app.dart) через ListenableBuilder.
///
/// Хранение поверх `LocalStorage.getOperational/setOperational`
/// (OperationalBox, local-only): после выхода пользователя и при
/// отсутствии сети настройки остаются на устройстве.
library;

import 'package:flutter/material.dart';

import '../../local_storage/local_storage.dart';

/// Ключ OperationalBox со значением [ThemeMode] ('light'|'dark'|'system').
const String themeModeStorageKey = 'ui.themeMode';

/// Ключ OperationalBox с кодом языка ('system'|'ru'|'en').
const String appLocaleStorageKey = 'ui.locale';

/// Контроллер настроек: ValueNotifier-ы читает MaterialApp в app.dart,
/// страница настроек пишет через [setThemeMode]/[setLocale].
class AppPreferences {
  AppPreferences._();

  /// Режим темы; умолчание — как в системе (прежнее поведение приложения,
  /// тёмная тема таймлайна включается по системной настройке).
  static final ValueNotifier<ThemeMode> themeMode =
      ValueNotifier<ThemeMode>(ThemeMode.system);

  /// Язык интерфейса; null — как в системе (resolutionCallback в app.dart).
  static final ValueNotifier<Locale?> locale = ValueNotifier<Locale?>(null);

  /// [ThemeMode] из сохранённой строки; неизвестное/пустое — как в системе.
  static ThemeMode parseThemeMode(String? raw) {
    switch (raw) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  static String encodeThemeMode(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.dark:
        return 'dark';
      case ThemeMode.system:
        return 'system';
    }
  }

  /// [Locale] из сохранённого кода; 'system'/неизвестное — как в системе.
  static Locale? parseLocale(String? raw) {
    if (raw == null) return null;
    if (raw == 'ru' || raw == 'en') return Locale(raw);
    return null;
  }

  static String encodeLocale(Locale? locale) =>
      locale == null ? 'system' : locale.languageCode;

  /// Загрузка сохранённых значений (два синхронных чтения OperationalBox).
  /// Вызывается после готовности локального хранилища (repository.init(),
  /// splash): до этого приложение работает с умолчаниями (система).
  static Future<void> load(LocalStorage storage) async {
    themeMode.value = parseThemeMode(storage.getOperational(themeModeStorageKey));
    locale.value = parseLocale(storage.getOperational(appLocaleStorageKey));
  }

  /// Смена темы: применяется сразу (уведомляет слушателей MaterialApp)
  /// и персистится.
  static Future<void> setThemeMode(LocalStorage storage, ThemeMode mode) async {
    themeMode.value = mode;
    await storage.setOperational(
        themeModeStorageKey, encodeThemeMode(mode));
  }

  /// Смена языка: null — «как в системе».
  static Future<void> setLocale(LocalStorage storage, Locale? newLocale) async {
    locale.value = newLocale;
    await storage.setOperational(appLocaleStorageKey, encodeLocale(newLocale));
  }
}
