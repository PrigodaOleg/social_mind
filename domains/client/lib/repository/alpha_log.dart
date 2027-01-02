/// Безопасный логгер альфы.
///
/// Правила (RFC #009/010, PR-A «chore/alpha-hygiene»):
/// - печатать ТОЛЬКО коды событий, id моделей/реестров и статусы;
/// - НИКОГДА не печатать содержание моделей (текст/транскрипт/маркеры
///   RawThought, названия задач, имена пользователей, UserState);
/// - НИКОГДА не печатать `exception.toString()`: из ошибки логируется
///   только тип рантайма. Тексты исключений могут содержать PII и
///   сырые сетевые детали и не должны попадать ни в консоль, ни в UI.
///
/// Заменяет прямые `print`/`debugPrint` в lib/.
import 'package:flutter/foundation.dart';

void alphaLog(
  String code, {
  String? id,
  String? status,
  Object? error,
  int? count,
}) {
  final parts = <String>['alpha: $code'];
  final idValue = id;
  if (idValue != null) parts.add('id=$idValue');
  final statusValue = status;
  if (statusValue != null) parts.add('status=$statusValue');
  if (count != null) parts.add('count=$count');
  if (error != null) parts.add('error=${error.runtimeType}');
  debugPrint(parts.join(' '));
}

/// Логирование списка id (например, конфликтующих моделей) — только id.
void alphaLogIds(String code, Iterable<String> ids) {
  debugPrint('alpha: $code ids=[${ids.join(',')}]');
}
