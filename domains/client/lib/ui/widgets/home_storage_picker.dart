import 'package:flutter/material.dart';
import 'package:kinnee/repository/repository.dart';

import '../l10n/app_localizations.dart';

/// Пикер «домашнего» хранилища на экранах входа (шаг 40, v1).
///
/// «Дом» = User.storageKey: хранилище, где живет кластер пользователя.
/// Каталог - [Repository.homeStorageChoices]: offered-типы выбираются
/// (в v1 это только RTDB), остальные строки каталога видны недействующими
/// с подписью «после строгих правил и проверки из РФ» (D10) и пометкой
/// «без push-уведомлений» (D11 - релей читает только RTDB). Firestore в
/// пикере не показывается (D9). Снять уже выбранный «дом» нельзя (D4) -
/// повторный тап по выбранному безвреден (страницы обрабатывают выбор
/// идемпотентно).
class HomeStoragePicker extends StatelessWidget {
  final Repository repository;

  /// Текущий выбор «дома»; null - ничего не выбрано (легаси без включенных
  /// offered-типов - пользователь выбирает тапом).
  final String? selectedType;

  /// Выбор offered-типа «домом».
  final ValueChanged<String> onSelect;

  /// Подзаголовок offered-строки: инстанс хранилища (сохраненный или
  /// дефолтный); null - строка без подзаголовка.
  final String? Function(String type) instanceOf;

  const HomeStoragePicker({
    super.key,
    required this.repository,
    required this.selectedType,
    required this.onSelect,
    required this.instanceOf,
  });

  String _displayName(AppLocalizations l, String type) {
    switch (type) {
      case 'FirebaseRealtimeDatabase':
        return l.loginStorageNameFirebase;
      case 'Appwrite':
        return l.loginStorageNameAppwrite;
      case 'Supabase':
        return l.loginStorageNameSupabase;
    }
    // Тип вне каталога (тестовые/кастомные фабрики) - показываем ключ.
    return type;
  }

  String _subtitle(AppLocalizations l, HomeStorageInfo info) {
    if (!info.offered) {
      // Недействующий тип (D10) + без пушей (D11).
      return '${l.loginStorageNotOffered} · ${l.loginStorageNoPushes}';
    }
    return instanceOf(info.type) ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      children: [
        for (final info in repository.homeStorageChoices)
          RadioListTile<String>(
            value: info.type,
            groupValue: selectedType,
            // Недействующие типы (D10) выбрать нельзя: радио погашено.
            onChanged:
                info.offered ? (value) => onSelect(info.type) : null,
            title: Text(_displayName(l, info.type)),
            subtitle: _subtitle(l, info).isEmpty
                ? null
                : Text(_subtitle(l, info)),
            dense: true,
          ),
      ],
    );
  }
}
