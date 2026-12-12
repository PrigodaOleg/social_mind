/// Чистая логика недельного скраббера нижнего дока: недели от первого дня
/// недели по локали телефона и короткие подписи дней. Без Flutter —
/// юнит-тесты в test/timeline/week_strip_test.dart.
library;

import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

/// Полночь начала недели, содержащей [day], где неделя начинается с
/// [firstDayOfWeek] — номер дня недели 1..7 (1 = понедельник,
/// 7 = воскресенье), как DateTime.weekday.
///
/// Источник значения в UI: MaterialLocalizations.firstDayOfWeekIndex
/// (0 = воскресенье, иначе индекс равен номеру дня недели первого дня).
DateTime weekStartFor(DateTime day, int firstDayOfWeek) {
  final d = DateTime(day.year, day.month, day.day);
  // Dart % возвращает неотрицательное значение: (2-7)%7 == 2 — неделя
  // корректно уходит назад через первый день.
  return d.subtract(Duration(days: (d.weekday - firstDayOfWeek) % 7));
}

/// Слот дня внутри его недели: 0 — первый день недели по локали.
/// Восстановление: weekStartFor(day, fdow).add(Duration(days: слот)) == day.
int weekDaySlot(DateTime day, int firstDayOfWeek) =>
    (day.weekday - firstDayOfWeek) % 7;

/// Короткая подпись дня недели («сб», «Sat») — abbreviated формат локали.
/// intl для ru отдаёт «сб.» с точкой — точку снимаем (стиль «сб 12»).
/// Данные локали инициализируем на месте (идемпотентно): под
/// flutter_localizations они уже загружены, в чистых юнит-тестах — нет.
String shortWeekdayLabel(DateTime day, String localeName) {
  initializeDateFormatting(localeName);
  return DateFormat.E(localeName).format(day).replaceAll('.', '');
}
