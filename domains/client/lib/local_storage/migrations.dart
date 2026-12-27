// Миграции данных на устройстве (шаг 10, PR 1): раннер с журналом
// применённых версий. Журнал — существующая OperationalBox-строка,
// читается и пишется штатными getOperational/setOperational: ни схема
// Isar, ни интерфейс LocalStorage не меняются.
//
// Контракт миграции: меняются только локальные данные (настройки,
// секреты, оперативные ключи, op-items) — в remote они не едут и в
// ребейзе не участвуют. Документы синхронизируемых моделей миграции
// не переписывают, пока все писатели хранилища не на новой форме;
// производные данные (копии экспонирования) не мигрируют никогда —
// их пересобирает сверка.
library;

import 'dart:async';
import 'dart:convert';

import 'package:kinnee/local_storage/local_storage.dart';

/// Ключ журнала в OperationalBox.
const String kDataMigrationsJournalKey = 'schema.data_migrations';

/// Текущая версия формы данных. Равна [kDataMigrations].last.version.
const int kCurrentDataVersion = 1;

/// Таймаут одной миграции. Миграции идут на критическом пути старта
/// (до `Repository.instance`), подвисшая миграция означала бы вечный
/// сплэш на каждом старте. Future при таймауте НЕ отменяется: миграция
/// может доделать работу в фоне — её исход логируется отдельной строкой,
/// в отчёт идёт [MigrationOutcome.failed] с `TimeoutException`.
const Duration kMigrationApplyTimeout = Duration(seconds: 30);

/// Одна миграция: упорядоченный шаг преобразования локальных данных.
class DataMigration {
  const DataMigration({
    required this.version,
    required this.name,
    required this.apply,
  });

  /// Версии строго возрастают с 1, без дыр.
  final int version;

  /// Для журнала и логов.
  final String name;

  final Future<void> Function(LocalStorage storage) apply;
}

Future<void> _applyNothing(LocalStorage storage) async {}

/// Упорядоченный список миграций. Первый и единственный элемент — базовая
/// версия 1: журнал появляется на каждом устройстве с первого запуска.
const List<DataMigration> kDataMigrations = <DataMigration>[
  DataMigration(version: 1, name: 'baseline', apply: _applyNothing),
];

/// Коды исхода прогона.
abstract final class MigrationOutcome {
  /// Миграции выполнены (или нечего было выполнять).
  static const String ok = 'ok';

  /// Список миграций некорректен (дыры/не с 1/версия не совпадает).
  static const String invalidList = 'invalid-list';

  /// Журнал впереди кода (на устройстве поставили более старую сборку).
  static const String downgrade = 'downgrade';

  /// Журнал не записывается и/или не читается обратно.
  static const String journalUnwritable = 'journal-unwritable';

  /// Raw-строка журнала есть, но не разобралась (битый JSON или чужая
  /// структура полей): миграции не выполняются, журнал не
  /// перезаписывается — он мог помнить применённое.
  static const String journalUnreadable = 'journal-unreadable';

  /// Миграция бросила исключение; старшие не запускались.
  static const String failed = 'failed';
}

/// Отчёт последнего прогона.
class MigrationReport {
  const MigrationReport({
    required this.outcome,
    required this.fromVersion,
    required this.toVersion,
    this.applied = const [],
    this.failed,
    this.error,
  });

  /// Один из [MigrationOutcome].
  final String outcome;

  /// Версия журнала до прогона (0 — журнала не было, он не разобрался
  /// или это чужой формат: v != 1 либо current не int; для downgrade
  /// разобранного журнала — его current).
  final int fromVersion;

  /// Версия после прогона — последняя версия, успешно записанная в
  /// журнал. Для [MigrationOutcome.ok] — последняя применённая; для
  /// [MigrationOutcome.failed] (включая таймаут) и journal-unwritable
  /// после apply — последняя подтверждённая запись, может быть больше
  /// [fromVersion] (ранние миграции прогона успели записаться); для
  /// остальных исходов совпадает с [fromVersion] (invalid-list и
  /// journal-unreadable — 0).
  final int toVersion;

  /// Применённые в этом прогоне миграции.
  final List<DataMigration> applied;

  /// Упавшая миграция ([MigrationOutcome.failed]).
  final DataMigration? failed;

  /// Ошибка упавшей миграции или неудавшейся записи журнала.
  final Object? error;

  @override
  String toString() =>
      'MigrationReport($outcome, $fromVersion -> $toVersion, '
      'applied: ${applied.map((m) => m.version).toList()}, '
      'failed: ${failed?.version}, error: $error)';
}

// --- Журнал ---------------------------------------------------------------

class _Journal {
  const _Journal({required this.current, required this.applied});
  final int current;
  final Map<String, String> applied;
}

/// Чем закончилось чтение журнала.
enum _JournalReadKind {
  /// Строки нет.
  absent,

  /// Разобрался в нашем формате (v == 1, current — int, applied —
  /// строки).
  parsed,

  /// Разобрался как JSON-объект, но это чужой/будущий формат (v != 1
  /// или current не int): трактуем как журнал впереди кода — запускать
  /// миграции и перезаписывать журнал нельзя, иначе даунгрейд повторил
  /// бы миграции на данных новой формы.
  foreign,

  /// Raw есть, но не разобрался: миграции не выполняются, журнал не
  /// перезаписывается.
  unreadable,
}

class _JournalRead {
  const _JournalRead(this.kind, {this.journal, this.raw});
  final _JournalReadKind kind;
  final _Journal? journal;

  /// Сырая строка журнала — для усечённого лога.
  final String? raw;
}

_JournalRead _readJournal(LocalStorage storage) {
  String? raw;
  try {
    raw = storage.getOperational(kDataMigrationsJournalKey);
  } catch (_) {
    return const _JournalRead(_JournalReadKind.absent);
  }
  if (raw == null) return const _JournalRead(_JournalReadKind.absent);
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return _JournalRead(_JournalReadKind.unreadable, raw: raw);
  }
  if (decoded is! Map<String, dynamic>) {
    return _JournalRead(_JournalReadKind.unreadable, raw: raw);
  }
  if (decoded['v'] != 1 || decoded['current'] is! int) {
    return _JournalRead(_JournalReadKind.foreign, raw: raw);
  }
  final applied = decoded['applied'];
  if (applied != null && applied is! Map<String, dynamic>) {
    return _JournalRead(_JournalReadKind.unreadable, raw: raw);
  }
  // Значения applied проверяем по одному: cast ленив и бросил бы
  // TypeError позже, из раннера — а тот бросать не имеет права.
  final parsed = <String, String>{};
  if (applied != null) {
    for (final entry in applied.entries) {
      final value = entry.value;
      if (value is! String) {
        return _JournalRead(_JournalReadKind.unreadable, raw: raw);
      }
      parsed[entry.key] = value;
    }
  }
  return _JournalRead(
    _JournalReadKind.parsed,
    journal: _Journal(
      current: decoded['current'] as int,
      applied: parsed,
    ),
  );
}

/// Усечённое начало raw-строки для лога: в журнале только номера версий
/// и ISO-даты, пользовательских данных нет.
String _journalHead(String? raw) {
  if (raw == null) return '<null>';
  final oneLine = raw.replaceAll('\n', ' ');
  const max = 120;
  return oneLine.length <= max ? oneLine : '${oneLine.substring(0, max)}…';
}

/// Пишет журнал и читает обратно. false — запись не удалась или не
/// читается (хранилище не открылось: у IsarStorage все записи молча нет).
Future<bool> _writeJournal(LocalStorage storage, _Journal journal) async {
  final String raw;
  try {
    raw = jsonEncode(<String, dynamic>{
      'v': 1,
      'current': journal.current,
      'applied': journal.applied,
    });
  } catch (_) {
    return false;
  }
  try {
    await storage.setOperational(kDataMigrationsJournalKey, raw);
  } catch (_) {
    return false;
  }
  try {
    return storage.getOperational(kDataMigrationsJournalKey) == raw;
  } catch (_) {
    return false;
  }
}

// --- Раннер ---------------------------------------------------------------

/// Отчёт последнего прогона на этом изоляте — для диагностики и тестов.
MigrationReport? lastMigrationReport;

/// Один выполняющийся прогон на хранилище: одновременный вызов ждёт тот
/// же результат.
final Map<LocalStorage, Future<MigrationReport>> _running =
    <LocalStorage, Future<MigrationReport>>{};

/// Выполняет миграции над [storage]. Никогда не бросает: любая ошибка —
/// в отчёт и в лог.
Future<MigrationReport> runDataMigrations(
  LocalStorage storage, {
  List<DataMigration> migrations = kDataMigrations,
  DateTime Function()? now,
}) {
  final existing = _running[storage];
  if (existing != null) return existing;
  final run = _run(storage, migrations, now);
  _running[storage] = run;
  // На каждый вызов — свой отчёт: последний завершённый прогон остаётся
  // в lastMigrationReport; из карты однопёрога убирает колбэк.
  // ignore() гасит результат производного future (и его ошибку, если
  // _run вдруг нарушит контракт): иначе ошибка приехала бы вторым
  // unhandled-error рядом с ошибкой самого run, отданного вызывающему.
  run.whenComplete(() {
    if (identical(_running[storage], run)) _running.remove(storage);
  }).ignore();
  return run;
}

Future<MigrationReport> _run(
  LocalStorage storage,
  List<DataMigration> migrations,
  DateTime Function()? now,
) async {
  // (1) Журнал: нет строки → пустой (версия 0). Raw есть, но не
  // разобрался → миграции не выполняются и журнал не трогаем: чужой
  // журнал мог помнить применённое, старт с 0 и перезапись повторили
  // бы миграции на данных новой формы. Наш формат, но чужая версия
  // (v != 1 или current не int) — как downgrade.
  final read = _readJournal(storage);
  if (read.kind == _JournalReadKind.unreadable ||
      read.kind == _JournalReadKind.foreign) {
    final foreign = read.kind == _JournalReadKind.foreign;
    final action = foreign
        ? 'treating as downgrade'
        : 'not running migrations, journal left untouched';
    print('Data migrations: journal ${read.kind.name} '
        '(head: ${_journalHead(read.raw)}), $action');
    lastMigrationReport = MigrationReport(
      outcome: foreign
          ? MigrationOutcome.downgrade
          : MigrationOutcome.journalUnreadable,
      fromVersion: 0,
      toVersion: 0,
    );
    return lastMigrationReport!;
  }
  final journal = read.journal;
  final currentVersion = journal?.current ?? 0;

  // (2) Один раз проверить список: ошибка программиста — ничего не выполнять.
  for (var i = 0; i < migrations.length; i++) {
    if (migrations[i].version != i + 1) {
      print('Data migrations: invalid list (version '
          '${migrations[i].version} at index $i), skipping');
      lastMigrationReport = MigrationReport(
        outcome: MigrationOutcome.invalidList,
        fromVersion: 0,
        toVersion: 0,
      );
      return lastMigrationReport!;
    }
  }
  // Согласованность константы кода с ДЕФОЛТНЫМ списком (тестовые списки
  // имеют свои версии): ошибка программиста в kCurrentDataVersion.
  if (identical(migrations, kDataMigrations) &&
      migrations.isNotEmpty &&
      kCurrentDataVersion != migrations.last.version) {
    print('Data migrations: invalid list (kCurrentDataVersion '
        '$kCurrentDataVersion != last ${migrations.last.version}), skipping');
    lastMigrationReport = MigrationReport(
      outcome: MigrationOutcome.invalidList,
      fromVersion: 0,
      toVersion: 0,
    );
    return lastMigrationReport!;
  }

  // (3) Журнал впереди кода: ничего не выполнять. Аддитивная совместимость
  // и толерантное чтение покрывают этот случай.
  final codeVersion =
      migrations.isEmpty ? kCurrentDataVersion : migrations.last.version;
  if (currentVersion > codeVersion) {
    print('Data migrations: journal at $currentVersion is ahead of code '
        '($codeVersion), skipping');
    lastMigrationReport = MigrationReport(
      outcome: MigrationOutcome.downgrade,
      fromVersion: currentVersion,
      toVersion: currentVersion,
    );
    return lastMigrationReport!;
  }

  // (4) Нет журнала — нет миграций: над хранилищем, которое
  // не может помнить применённое, миграции не выполняются.
  final effective = journal ?? const _Journal(current: 0, applied: {});
  final writable = await _writeJournal(storage, effective);
  if (!writable) {
    print('Data migrations: journal unwritable, skipping');
    lastMigrationReport = MigrationReport(
      outcome: MigrationOutcome.journalUnwritable,
      fromVersion: currentVersion,
      toVersion: currentVersion,
    );
    return lastMigrationReport!;
  }

  // (5) Выполнить по одной; после каждой — записать и перечитать журнал.
  var journalNow = effective;
  final appliedMigrations = <DataMigration>[];
  for (final migration in migrations) {
    if (migration.version != journalNow.current + 1) continue;
    // Future.sync превращает синхронный throw не-async замыкания в
    // завершённый ошибкой future: из раннера наружу ничего не вылетает
    // (контракт «никогда не бросает»).
    final applyFuture = Future<void>.sync(() => migration.apply(storage));
    // Future при таймауте не отменяется: миграция может доделать работу
    // в фоне после kMigrationApplyTimeout. Оба исхода фонового
    // завершения логируем отдельной строкой (и этим же снимаем ошибку
    // с future — иначе unhandled error).
    var timedOut = false;
    unawaited(applyFuture.then<void>(
      (_) {
        if (timedOut) {
          print('Data migration ${migration.version} (${migration.name}) '
              'finished after apply timeout');
        }
      },
      onError: (Object error) {
        if (timedOut) {
          print('Data migration ${migration.version} (${migration.name}) '
              'failed after apply timeout: $error');
        }
      },
    ));
    try {
      await applyFuture.timeout(kMigrationApplyTimeout);
    } on TimeoutException catch (error) {
      timedOut = true;
      print('Data migration ${migration.version} (${migration.name}) '
          'timed out (${kMigrationApplyTimeout.inSeconds}s), reporting '
          'failed; the apply future keeps running in the background');
      lastMigrationReport = MigrationReport(
        outcome: MigrationOutcome.failed,
        fromVersion: currentVersion,
        toVersion: journalNow.current,
        applied: appliedMigrations,
        failed: migration,
        error: error,
      );
      return lastMigrationReport!;
    } catch (error) {
      print('Data migration ${migration.version} (${migration.name}) '
          'failed: $error');
      lastMigrationReport = MigrationReport(
        outcome: MigrationOutcome.failed,
        fromVersion: currentVersion,
        toVersion: journalNow.current,
        applied: appliedMigrations,
        failed: migration,
        error: error,
      );
      return lastMigrationReport!;
    }
    final next = _Journal(
      current: migration.version,
      applied: {
        ...journalNow.applied,
        migration.version.toString():
            (now?.call() ?? DateTime.now()).toUtc().toIso8601String(),
      },
    );
    if (!await _writeJournal(storage, next)) {
      print('Data migrations: journal unwritable after migration '
          '${migration.version}, stopping');
      lastMigrationReport = MigrationReport(
        outcome: MigrationOutcome.journalUnwritable,
        fromVersion: currentVersion,
        toVersion: journalNow.current,
        applied: appliedMigrations,
        error: 'journal write after migration ${migration.version} failed',
      );
      return lastMigrationReport!;
    }
    journalNow = next;
    appliedMigrations.add(migration);
  }

  lastMigrationReport = MigrationReport(
    outcome: MigrationOutcome.ok,
    fromVersion: currentVersion,
    toVersion: journalNow.current,
    applied: appliedMigrations,
  );
  return lastMigrationReport!;
}
