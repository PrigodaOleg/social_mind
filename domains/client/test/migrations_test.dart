import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:kinnee/local_storage/isar/isar_storage.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/local_storage/migrations.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_plus/isar_plus.dart';

import 'fake_local_storage.dart';

/// Стаб с картой журнала и per-user настройками: зеркало семантики
/// IsarStorage (get/setOperational и настройки), без Isar.
class _StubStorage extends FakeLocalStorage {
  final settingsBox = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => settingsBox[userId];

  @override
  Future<void> setUserSettings(
      String userId, Map<String, dynamic> settings) async {
    settingsBox[userId] = settings;
  }
}

/// Стаб, у которого запись журнала не читается обратно («нет журнала —
/// нет миграций»).
class _UnwritableJournalStorage extends _StubStorage {
  @override
  String? getOperational(String key) => null;
}

/// Стаб: хранилище перестаёт принимать записи журнала с current 1
/// («умерло» между apply и записью журнала — как IsarStorage с
/// закрытым store: записи молча нет, читается прежняя строка).
class _MidRunUnwritableStorage extends _StubStorage {
  @override
  Future<void> setOperational(String key, String value) async {
    if (key == kDataMigrationsJournalKey && value.contains('"current":1')) {
      // Запись молча теряется.
      return;
    }
    return super.setOperational(key, value);
  }
}

void main() async {
  group('runDataMigrations (in-memory)', () {
    test('миграция применяется один раз', () async {
      final storage = _StubStorage();
      var counter = 0;
      final report = await runDataMigrations(
        storage,
        migrations: [
          DataMigration(version: 1, name: 'counter', apply: (s) async {
            counter++;
          }),
        ],
        now: () => DateTime.parse('2026-12-26T00:00:00Z'),
      );
      expect(report.outcome, MigrationOutcome.ok);
      expect(report.fromVersion, 0);
      expect(report.toVersion, 1);
      expect(counter, 1);

      final journal =
          jsonDecode(storage.operational[kDataMigrationsJournalKey]!)
              as Map<String, dynamic>;
      expect(journal['current'], 1);
      expect((journal['applied'] as Map)['1'],
          '2026-12-26T00:00:00.000Z');
    });

    test('повторный старт не применяет повторно', () async {
      final storage = _StubStorage();
      var counter = 0;
      var ticks = 0;
      DateTime now() => DateTime.fromMillisecondsSinceEpoch(ticks++);
      final migrations = [
        DataMigration(version: 1, name: 'counter', apply: (s) async {
          counter++;
        }),
      ];
      await runDataMigrations(storage, migrations: migrations, now: now);
      final firstJournal =
          storage.operational[kDataMigrationsJournalKey]!;
      final report = await runDataMigrations(
          storage, migrations: migrations, now: now);
      expect(report.outcome, MigrationOutcome.ok);
      expect(counter, 1);
      expect(storage.operational[kDataMigrationsJournalKey], firstJournal);
    });

    test('упавшая миграция не трогает данные', () async {
      final storage = _StubStorage();
      // Данные до прогона: модель и настройки.
      final model = Task(
          id: 't1',
          title: 'task',
          originatorId: 'me');
      await storage.storeItem(model);
      await storage.setUserSettings('me', {'theme': 'dark'});
      var thirdCalled = false;
      var counter = 0;
      Object? thrown;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'noop', apply: (_) async {}),
        DataMigration(version: 2, name: 'boom', apply: (_) async {
          thrown = StateError('boom');
          throw thrown!;
        }),
        DataMigration(version: 3, name: 'counter', apply: (_) async {
          thirdCalled = true;
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.failed);
      expect(report.failed?.version, 2);
      expect(report.error, thrown);
      expect(thirdCalled, isFalse);
      expect(counter, 0);
      // toVersion — последняя записанная версия (1 успела записаться
      // до падения второй).
      expect(report.toVersion, 1);

      final journal =
          jsonDecode(storage.operational[kDataMigrationsJournalKey]!)
              as Map<String, dynamic>;
      expect(journal['current'], 1);
      // Данные побайтно те же.
      expect(storage.storedModels['t1']!.toJson(), model.toJson());
      expect(storage.settingsBox['me'], {'theme': 'dark'});

      // Повторный прогон без падающей применяет 2 и 3 ровно по одному разу.
      final report2 = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'noop', apply: (_) async {}),
        DataMigration(version: 2, name: 'fill', apply: (_) async {
          counter++;
        }),
        DataMigration(version: 3, name: 'counter', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report2.outcome, MigrationOutcome.ok);
      expect(report2.applied.map((m) => m.version).toList(), [2, 3]);
      expect(counter, 2);
      final journal2 =
          jsonDecode(storage.operational[kDataMigrationsJournalKey]!)
              as Map<String, dynamic>;
      expect(journal2['current'], 3);
      expect((journal2['applied'] as Map).keys.toSet(), {'1', '2', '3'});
    });

    test('синхронный throw не-async замыкания — failed, раннер не бросает',
        () async {
      final storage = _StubStorage();
      final error = StateError('sync boom');
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'sync-boom',
            apply: (_) => throw error),
      ]);
      expect(report.outcome, MigrationOutcome.failed);
      expect(report.failed?.version, 1);
      expect(report.error, error);
    });

    test('дыра в списке версий — invalid-list, ничего не выполняется',
        () async {
      final storage = _StubStorage();
      var counter = 0;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'a', apply: (_) async {}),
        DataMigration(version: 3, name: 'b', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.invalidList);
      expect(counter, 0);
      expect(storage.operational.containsKey(kDataMigrationsJournalKey),
          isFalse);
    });

    test('список не с 1 — invalid-list', () async {
      final storage = _StubStorage();
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 2, name: 'a', apply: (_) async {}),
      ]);
      expect(report.outcome, MigrationOutcome.invalidList);
    });

    test('журнал впереди кода — downgrade, ничего не выполняется',
        () async {
      final storage = _StubStorage();
      storage.operational[kDataMigrationsJournalKey] =
          jsonEncode({'v': 1, 'current': 5, 'applied': {'1': 'x'}});
      var counter = 0;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'a', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.downgrade);
      expect(counter, 0);
      // Журнал не переписан.
      expect(
        jsonDecode(storage.operational[kDataMigrationsJournalKey]!),
        {'v': 1, 'current': 5, 'applied': {'1': 'x'}},
      );
    });

    test('журнал не записывается — journal-unwritable, миграции не '
        'запускаются', () async {
      final storage = _UnwritableJournalStorage();
      var applied = false;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'a', apply: (_) async {
          applied = true;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.journalUnwritable);
      expect(applied, isFalse);
    });

    test('неразбираемый журнал — миграции не выполняются, журнал не '
        'перезаписывается', () async {
      final storage = _StubStorage();
      const raw = 'not json';
      storage.operational[kDataMigrationsJournalKey] = raw;
      var counter = 0;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'counter', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.journalUnreadable);
      expect(report.fromVersion, 0);
      expect(report.toVersion, 0);
      expect(counter, 0);
      // Журнал остался побайтно тем же.
      expect(storage.operational[kDataMigrationsJournalKey], raw);
    });

    test('не-строчные значения applied — журнал неразбираем', () async {
      final storage = _StubStorage();
      final raw = jsonEncode({
        'v': 1,
        'current': 1,
        'applied': {'1': 42},
      });
      storage.operational[kDataMigrationsJournalKey] = raw;
      var counter = 0;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'noop', apply: (_) async {}),
        DataMigration(version: 2, name: 'counter', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.journalUnreadable);
      expect(counter, 0);
      expect(storage.operational[kDataMigrationsJournalKey], raw);
    });

    test('журнал — валидный JSON, но не объект — journal-unreadable',
        () async {
      final storage = _StubStorage();
      const raw = '[1,2]';
      storage.operational[kDataMigrationsJournalKey] = raw;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'noop', apply: (_) async {}),
      ]);
      expect(report.outcome, MigrationOutcome.journalUnreadable);
      expect(storage.operational[kDataMigrationsJournalKey], raw);
    });

    test('applied не Map — journal-unreadable', () async {
      final storage = _StubStorage();
      final raw = jsonEncode({
        'v': 1,
        'current': 1,
        'applied': ['x'],
      });
      storage.operational[kDataMigrationsJournalKey] = raw;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'noop', apply: (_) async {}),
      ]);
      expect(report.outcome, MigrationOutcome.journalUnreadable);
      expect(storage.operational[kDataMigrationsJournalKey], raw);
    });

    test('v != 1 — downgrade, журнал не тронут', () async {
      final storage = _StubStorage();
      final raw = jsonEncode({
        'v': 2,
        'current': 1,
        'applied': {'1': 'x'},
      });
      storage.operational[kDataMigrationsJournalKey] = raw;
      var counter = 0;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'counter', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.downgrade);
      expect(counter, 0);
      expect(storage.operational[kDataMigrationsJournalKey], raw);
    });

    test('current не int — downgrade, журнал не тронут', () async {
      final storage = _StubStorage();
      final raw = jsonEncode({
        'v': 1,
        'current': '1',
        'applied': {'1': 'x'},
      });
      storage.operational[kDataMigrationsJournalKey] = raw;
      var counter = 0;
      final report = await runDataMigrations(storage, migrations: [
        DataMigration(version: 1, name: 'counter', apply: (_) async {
          counter++;
        }),
      ]);
      expect(report.outcome, MigrationOutcome.downgrade);
      expect(counter, 0);
      expect(storage.operational[kDataMigrationsJournalKey], raw);
    });

    test('apply прошёл, журнал не записался — journal-unwritable и '
        'повтор на следующем старте', () async {
      final storage = _MidRunUnwritableStorage();
      var counter = 0;
      var secondApplied = false;
      final migrations = [
        DataMigration(version: 1, name: 'counter', apply: (_) async {
          counter++;
        }),
        DataMigration(version: 2, name: 'second', apply: (_) async {
          secondApplied = true;
        }),
      ];
      final report = await runDataMigrations(storage, migrations: migrations);
      // Первая миграция данные уже тронула, но журнал на неё не
      // записался; вторая не запускалась.
      expect(report.outcome, MigrationOutcome.journalUnwritable);
      expect(report.applied.map((m) => m.version).toList(), isEmpty);
      expect(counter, 1);
      expect(secondApplied, isFalse);
      final journal = jsonDecode(storage.operational[kDataMigrationsJournalKey]!)
          as Map<String, dynamic>;
      expect(journal['current'], 0);

      // Следующий старт: миграция 1 выполняется повторно (идемпотентность
      // — контракт автора миграции), снова упирается в unwritable.
      final report2 = await runDataMigrations(storage, migrations: migrations);
      expect(report2.outcome, MigrationOutcome.journalUnwritable);
      expect(counter, 2);
      expect(secondApplied, isFalse);
    });

    test('два одновременных вызова — один прогон', () async {
      final storage = _StubStorage();
      var counter = 0;
      final gate = Completer<void>();
      final migrations = [
        DataMigration(version: 1, name: 'slow', apply: (_) async {
          counter++;
          await gate.future;
        }),
      ];
      final first = runDataMigrations(storage, migrations: migrations);
      final second = runDataMigrations(storage, migrations: migrations);
      gate.complete();
      final reports = await Future.wait([first, second]);
      expect(counter, 1);
      expect(identical(reports[0], reports[1]), isTrue);
    });

    test('последний отчёт доступен статически', () async {
      final storage = _StubStorage();
      final report =
          await runDataMigrations(storage, migrations: const []);
      expect(identical(lastMigrationReport, report), isTrue);
    });

    test('Repository.init() выполняет миграции до удалённых хранилищ и не '
        'бросает при неготовом журнале', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final trace = <String>[];
      final storage = _StubStorage();
      storage.userId = 'me';
      // Транспорт 'prod' с инстансом в настройках (вложенный путь — как
      // читает getDeep): initRemoteStorages вызывает у него init() - туда
      // и смотрим порядок. Отметки порядка: запись журнала, init транспорта.
      storage.settingsBox['me'] = {
        'remote_storages': {
          'prod': {'instance': 'inst'},
        },
      };
      final traced = _TracedStorage(storage, trace);
      final remote = _TracedRemoteStorage(trace);
      final repo = Repository(
        localStorage: traced,
        remoteStorages: {'prod': remote},
      );
      await repo.init();
      expect(trace, contains('remote-init'), reason: 'trace=$trace');
      expect(trace.indexOf('journal'), lessThan(trace.indexOf('remote-init')),
          reason: 'trace=$trace');
      // Хранилище, где журнал не пишется: init() не бросает.
      final deadStorage = _UnwritableJournalStorage();
      deadStorage.userId = 'me';
      final deadRepo = Repository(
        localStorage: deadStorage,
        remoteStorages: {'prod': _TracedRemoteStorage([])},
      );
      await deadRepo.init();
      expect(identical(Repository.instance, deadRepo), isTrue);
    });
  });

  group('runDataMigrations (Isar)', () {
    late Directory isarDir;
    late IsarStorage storage;

    TestWidgetsFlutterBinding.ensureInitialized();

    setUpAll(() async {
      isarDir =
          await Directory.systemTemp.createTemp('kinnee_migrations_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall methodCall) async {
          if (methodCall.method == 'getApplicationDocumentsDirectory') {
            return isarDir.path;
          }
          return null;
        },
      );
      // https://github.com/ahmtydn/isar_plus/releases?q=1.2.6&expanded=true
      if (Platform.isWindows) await Isar.initialize('test/isar_windows_x64.dll');
      if (Platform.isLinux) await Isar.initialize('test/libisar_linux_x64.so');
      if (Platform.isMacOS) await Isar.initialize('test/libisar_macos.dylib');
      storage = IsarStorage();
      await storage.init();
    });

    tearDownAll(() {
      storage.isar.close(deleteFromDisk: true);
      isarDir.deleteSync(recursive: true);
    });

    final migrations = [
      DataMigration(version: 1, name: 'counter', apply: (s) async {}),
    ];

    test('журнал переживает перезапуск', () async {
      var counter = 0;
      final withCounter = [
        DataMigration(version: 1, name: 'counter', apply: (_) async {
          counter++;
        }),
      ];
      var ticks = 0;
      DateTime now() => DateTime.fromMillisecondsSinceEpoch(ticks++);
      final report = await runDataMigrations(storage,
          migrations: withCounter, now: now);
      expect(report.outcome, MigrationOutcome.ok);
      expect(counter, 1);
      final firstJournal =
          storage.getOperational(kDataMigrationsJournalKey)!;
      expect(firstJournal, isNotEmpty);

      // «Перезапуск»: закрыть Isar, открыть новое хранилище.
      storage.isar.close(deleteFromDisk: false);
      final fresh = IsarStorage();
      await fresh.init();
      final report2 =
          await runDataMigrations(fresh, migrations: withCounter, now: now);
      expect(report2.outcome, MigrationOutcome.ok);
      expect(counter, 1);
      expect(fresh.getOperational(kDataMigrationsJournalKey), firstJournal);
      storage = fresh;
    });

    test('baseline-список по умолчанию проходит штатно', () async {
      final report = await runDataMigrations(storage);
      expect(report.outcome, MigrationOutcome.ok);
      // Повторный прогон — нечего выполнять.
      final report2 = await runDataMigrations(storage, migrations: migrations);
      expect(report2.outcome, MigrationOutcome.ok);
      expect(report2.applied, isEmpty);
    });
  });
}

class _TracedStorage extends _StubStorage {
  _TracedStorage(_StubStorage inner, this.trace) : _inner = inner;
  final _StubStorage _inner;
  final List<String> trace;

  @override
  String? getUserId() => _inner.getUserId();

  @override
  Future<void> setUserId(String id) => _inner.setUserId(id);

  @override
  dynamic getItem({required String id}) {
    // Как в MockLocalStorage repository_test: пользователь есть, настройки
    // гидрируются из getUserSettings.
    if (id == 'me') return User(id: 'me', name: 'me');
    return _inner.getItem(id: id);
  }

  @override
  String? getOperational(String key) {
    trace.add(key == kDataMigrationsJournalKey ? 'journal' : 'op:$key');
    return _inner.getOperational(key);
  }

  @override
  Future<void> setOperational(String key, String value) {
    trace.add(key == kDataMigrationsJournalKey ? 'journal' : 'op:$key');
    return _inner.setOperational(key, value);
  }

  @override
  Map<String, dynamic>? getUserSettings(String userId) =>
      _inner.getUserSettings(userId);

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) =>
      _inner.setUserSettings(userId, settings);
}

class _TracedRemoteStorage extends RemoteStorage {
  _TracedRemoteStorage(this.trace);
  final List<String> trace;

  @override
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    trace.add('remote-init');
    return false;
  }
}
