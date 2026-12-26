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

  /// Версия журнала до прогона (0 — журнала не было или он не разобрался).
  final int fromVersion;

  /// Версия после прогона (для [MigrationOutcome.ok] — от [fromVersion]
  /// до последней применённой; иначе совпадает с [fromVersion], кроме
  /// [MigrationOutcome.invalidList], где 0).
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

_Journal? _readJournal(LocalStorage storage) {
  String? raw;
  try {
    raw = storage.getOperational(kDataMigrationsJournalKey);
  } catch (_) {
    return null;
  }
  if (raw == null) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    final current = decoded['current'];
    final applied = decoded['applied'];
    if (current is! int) return null;
    if (applied != null && applied is! Map<String, dynamic>) return null;
    return _Journal(
      current: current,
      applied: applied?.cast<String, String>() ?? <String, String>{},
    );
  } catch (_) {
    return null;
  }
}

/// Пишет журнал и читает обратно. false — запись не читается
/// (хранилище не открылось: у IsarStorage все записи молча нет).
Future<bool> _writeJournal(LocalStorage storage, _Journal journal) async {
  final raw = jsonEncode(<String, dynamic>{
    'v': 1,
    'current': journal.current,
    'applied': journal.applied,
  });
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
  run.whenComplete(() {
    if (identical(_running[storage], run)) _running.remove(storage);
  });
  return run;
}

Future<MigrationReport> _run(
  LocalStorage storage,
  List<DataMigration> migrations,
  DateTime Function()? now,
) async {
  // (1) Журнал: нет строки или не разобрался → пустой (версия 0).
  // Повторный прогон идемпотентных миграций безопасен.
  final journal = _readJournal(storage);
  if (journal == null) {
    String? raw;
    try {
      raw = storage.getOperational(kDataMigrationsJournalKey);
    } catch (_) {
      raw = null;
    }
    if (raw != null) {
      print('Data migrations: journal unreadable, starting from version 0');
    }
  }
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

  // (5, до выполнения) Нет журнала — нет миграций: над хранилищем, которое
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

  // (4) Выполнить по одной; после каждой — записать и перечитать журнал.
  var journalNow = effective;
  final appliedMigrations = <DataMigration>[];
  for (final migration in migrations) {
    if (migration.version != journalNow.current + 1) continue;
    try {
      await migration.apply(storage);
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
