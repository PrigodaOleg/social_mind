// Фаззинг/property-based слоя синка (шаг 56, развитие A7 из
// test/local_database_test.dart).
//
// В ПР входят детерминированные сценарии против эталонной книги:
// «N частичных окон подряд» (слабость A7 - байт-в-байт строки удержанных,
// продвижение базы отправленных), F1/F2 - находки ревью 5.4 #215
// («входящие с remote не откатываются», «удалённая не воскресает по
// мёртвой строке») и mesh-конверты с базой (правило 4, эхо, дедуп по ref).
//
// Случайный генератор (фиксированные seed; операции edit/batch/cycle/deny/
// remote-change/LOCK+restart; сверка книги с реальным Isar и зеркалом
// после каждой операции) подготовлен здесь как основа follow-up: его
// эталонная книга расходится с реальным конвейером на пересечении
// «рестарт под замком -> удержанные pend-строки -> deny/ребейз» (точная
// модель pend-строк после потери очереди при рестарте требует трассировки
// syncedThisTime и registryId-штампов; журнал операций и дампы строк
// встроены в assertBook для отладки красных).
//
// Удаления покрыты: F2 (воскрешение), C13 (область отката), группой A
// на Isar (A1-A7, test/local_database_test.dart).
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_plus/isar_plus.dart';
import 'package:kinnee/local_storage/isar/isar_storage.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';

/// setMeshEnabled пишет настройки пользователя - базовый стаб без
/// переопределения роняет запись (try/catch в setMeshEnabled гасит) и
/// mesh не поднимается (как в mesh_repository_relay_test.dart).
class _SettingsMemoryLocalStorage extends MemoryLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(
    String userId,
    Map<String, dynamic> settings,
  ) async {
    userSettings[userId] = settings;
  }
}

const _meshCfg = MeshStorageConfig(
  pushTimeout: Duration(seconds: 5),
  handshakeTimeout: Duration(seconds: 3),
  connectTimeout: Duration(seconds: 3),
  pairingApprovalTimeout: Duration(seconds: 5),
);

/// Транспорт с картой raw-документов и стражами отказов (по образцу
/// _SchemaRemote из storage_schema_test.dart).
class _FuzzRemote extends RemoteStorage {
  _FuzzRemote() : checkRegistryHead = true;

  final Map<String, dynamic> doc = {};
  bool ready = true;
  RemoteStorageWriteCollision? throwOnSave;
  RemoteStorageUnavailable? throwUnavailable;
  final registries = <String, Registry>{};
  final modelsById = <String, Model>{};
  final savedBatches = <Map<String, dynamic>>[];

  /// Условная запись по голове реестра (как прод-транспорты): в фаззере
  /// включена всегда - удалённый впереди означает коллизию и ребейз.
  final bool checkRegistryHead;

  _FuzzRemote.withHeadGate(this.checkRegistryHead);

  factory _FuzzRemote.cloneOf(_FuzzRemote other) {
    final clone = _FuzzRemote.withHeadGate(other.checkRegistryHead);
    clone
      ..doc.addAll(other.doc)
      ..registries.addAll(other.registries)
      ..modelsById.addAll(other.modelsById);
    return clone;
  }

  @override
  bool get isReady => ready;

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async => doc[path];

  @override
  Future<bool> saveRaw(
    String path,
    Map<String, dynamic> json, {
    bool merge = false,
  }) async {
    doc[path] = merge ? {...(doc[path] ?? const {}), ...json} : json;
    return true;
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    doc[path] = value;
    return true;
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    return {
      for (final id in ids)
        if (modelsById[id] != null) id as String: modelsById[id]!,
    };
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    final wanted = <String, int?>{
      for (final id in ids ?? const <String>[]) id: null,
    };
    if (idsCounts != null) {
      for (final entry in idsCounts) {
        wanted[entry.$1] = entry.$2;
      }
    }
    final result = <String, Registry>{};
    for (final entry in wanted.entries) {
      final stored = registries[entry.key];
      if (stored == null) continue;
      final limit = entry.value ?? count;
      final sorted = stored.transactions.entries.toList()
        ..sort((a, b) => b.key.compareTo(a.key));
      result[entry.key] = Registry(
        id: stored.id,
        parentId: stored.parentId,
        transactions: {
          for (final t in sorted.take(limit)) t.key: t.value.copyWith(),
        },
      );
    }
    return result;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    final gate = throwOnSave;
    if (gate != null) throw gate;
    if (checkRegistryHead) {
      for (final entry in items.entries) {
        final value = entry.value;
        if (value is! Registry) continue;
        final stored = registries[entry.key];
        if (stored == null) continue;
        final lastIncoming = _lastIdx(value);
        final lastStored = _lastIdx(stored);
        if (lastIncoming <= lastStored) {
          throw RemoteStorageWriteCollision('denied', 409);
        }
      }
    }
    for (final entry in items.entries) {
      final value = entry.value;
      if (value is Registry) registries[entry.key] = value;
      if (value is Model) modelsById[entry.key] = value;
    }
    savedBatches.add(items);
    return items.length;
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async => items.length;

  static int _lastIdx(Registry registry) =>
      registry.transactions.keys.fold<int>(0, (m, k) => k > m ? k : m);
}

String? _enc(Map<String, dynamic>? json) => json == null
    ? null
    : jsonEncode({...json}..remove('registryId'));

String? _encString(String? rowJson) {
  if (rowJson == null) return null;
  final decoded = jsonDecode(rowJson) as Map<String, dynamic>;
  return _enc(decoded);
}

Model _modelOf(String id, Map<String, dynamic> json) => id == 'd1'
    ? Domain.fromJson(json)
    : User.fromJson(json);

/// Новое состояние фикстуры: у User меняются name и description, у домена -
/// title (канонический toJson, книга сверяется строкой JSON).
Map<String, dynamic> _nextState(String id, int version) {
  final Model model;
  if (id == 'd1') {
    model = Domain(id: id, title: 'D$version', originatorId: 'me')
      ..storageKey = 'b';
  } else {
    model = (User(id: id, name: 'v$version')..storageKey = 'a')
        .copyWith(description: 'd$version');
  }
  return model.toJson();
}

/// Книга: ожидаемые строки cur/base/pend каждой модели + очередь правок,
/// очередь удалений, запрошенные входящие id и «чужие» головы реестров.
class _Book {
  final base = <String, Map<String, dynamic>?>{};
  final pend = <String, Map<String, dynamic>?>{};
  final cur = <String, Map<String, dynamic>?>{};
  final queued = <String, Map<String, dynamic>>{};
  final pendingDeletes = <String>{};
  final requested = <String>{};
  final remoteAhead = <String>{};
  /// Известные id реестров контейнеров: синк штампует registryId на
  /// ОТПРАВЛЯЕМЫЙ экземпляр - сохранённое состояние несёт его.
  final registryIds = <String, String>{};

  final List<String> ids;

  _Book(this.ids) {
    for (final id in ids) {
      base[id] = null;
      pend[id] = null;
      cur[id] = null;
    }
  }

  /// A7-семантика storeItem/storeItems: правка существующей переснимает
  /// базу только если строки окна ещё нет; восстановление удалённой
  /// перезаписывает базу созданием.
  void applyEdit(String id, Map<String, dynamic> json) {
    // Копии: pend/cur/base держат независимые карты - штампы и _enc не
    // должны протекать между слотами (алиасинг маскирует расхождения).
    final copy = Map<String, dynamic>.of(json);
    if (cur[id] != null) {
      if (base[id] == null) base[id] = Map.of(cur[id]!);
      pend[id] = copy;
    } else {
      base[id] = copy;
      pend[id] = null;
    }
    cur[id] = Map.of(copy);
    queued[id] = Map.of(copy);
  }

  void delete(String id) {
    assert(id != 'me', 'me в фаззере не удаляется');
    queued.remove(id);
    pendingDeletes.add(id);
  }
}

class _Fuzz {
  final int seed;
  final Random rng;
  final LocalStorage storage;
  final bool onIsar;
  final _Book book;
  final Map<String, String> routes;
  /// Журнал операций: попадает в reason упавшего expect'а - сид + шаги
  /// воспроизводят красный без повторного прогона.
  final journal = <String>[];

  _FuzzRemote remoteA = _FuzzRemote();
  late final _FuzzRemote remoteB = _FuzzRemote();
  late Repository repo;
  int version = 0;
  bool locked = false;
  int? syncListenerId;

  _Fuzz({
    required this.seed,
    required this.storage,
    required this.onIsar,
    required List<String> ids,
  })  : rng = Random(seed),
        book = _Book(ids),
        routes = {for (final id in ids) id: (id == 'd1' ? 'b' : 'a')};

  Map<String, dynamic> nextState(String id) => _nextState(id, ++version);

  Future<void> start() async {
    final initial = <String, Model>{
      for (final id in book.ids)
        id: _modelOf(id, _nextState(id, ++version)),
    };
    await storage.storeItems(initial);
    for (final entry in initial.entries) {
      final json = entry.value.toJson();
      book.cur[entry.key] = json;
      book.base[entry.key] = json;
    }
    _spawnRepo();
  }

  void _spawnRepo({_FuzzRemote? remoteAOverride}) {
    remoteA = remoteAOverride ?? _FuzzRemote.cloneOf(remoteA);
    repo = Repository(
      localStorage: storage,
      remoteStorages: {'a': remoteA, 'b': remoteB},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);
    syncListenerId = repo.addSyncListener((_, __) {}, (_a, _b) {});
  }

  /// Сверка книги с хранилищем после каждой операции.
  Future<void> assertBook(String reason) async {
    for (final id in book.ids) {
      var rowsDump = '<mirror>';
      if (onIsar) {
        final raw = _isarRows(id);
        rowsDump = [
          for (final r in raw) '${r['idx']}:${_encString(r['data'] as String?)}',
        ].join(' | ');
      }
      final failReason =
          '$reason | $id: b=${book.base[id]} p=${book.pend[id]} '
          'c=${book.cur[id]} q=${book.queued.containsKey(id)} '
          'del=${book.pendingDeletes.contains(id)} '
          'ahead=${book.remoteAhead.contains(id)} '
          'reg=${book.registryIds[id]} | rows: $rowsDump | '
          '${journal.join(' -> ')}';
      if (onIsar) {
        final h = _isarHead();
        final rows = _isarRows(id);
        // I9: не более трёх строк, индексы только 0, H, H+1.
        expect(rows.length, lessThanOrEqualTo(3), reason: 'I9 ($id) $failReason');
        for (final r in rows) {
          expect([0, h, h + 1], contains(r['idx']),
              reason: 'I9 ($id) $failReason');
        }
        final hasPend = rows.any((r) => r['idx'] == h + 1);
        if (hasPend) {
          // I2: pend существует только вместе с базой.
          expect(rows.any((r) => r['idx'] == h), isTrue,
              reason: 'I2 ($id) $failReason');
        }
        expect(_rowAt(rows, h), _enc(book.base[id]),
            reason: 'I3/base ($id) $failReason');
        expect(_rowAt(rows, h + 1), _enc(book.pend[id]),
            reason: 'pend ($id) $failReason');
        expect(_rowAt(rows, 0), _enc(book.cur[id]),
            reason: 'cur ($id) $failReason');
        // I4: чтение неразрушающее, повторные getNext равны.
        final next1 = storage.getNextItemsFromHistoryQueue();
        final next2 = storage.getNextItemsFromHistoryQueue();
        expect(
          {
            for (final e in next1.entries)
              e.key: _enc((e.value as Model).toJson()),
          },
          {
            for (final e in next2.entries)
              e.key: _enc((e.value as Model).toJson()),
          },
          reason: 'I4 $failReason',
        );
        for (final e in next1.entries) {
          expect(_enc((e.value as Model).toJson()), _enc(book.base[e.key]),
              reason: 'getNext = base (${e.key}) $failReason');
        }
      } else {
        final mirror = storage as MemoryLocalStorage;
        final actualCur = mirror.modelsMap[id];
        expect(actualCur == null ? null : _enc(actualCur.toJson()),
            _enc(book.cur[id]), reason: 'cur ($id) $failReason');
        final actualBase = mirror.historyQueue[id];
        // Зеркальный clear держит base := cur (строки не снимает), Isar
        // снимает base без pend - при base == null книги допускаем оба.
        final expectedBase = book.base[id] != null
            ? _enc(book.base[id])
            : (book.pend[id] == null && book.cur[id] != null)
                ? anyOf(isNull, _enc(book.cur[id]))
                : isNull;
        expect(actualBase == null ? null : _enc(actualBase.toJson()),
            expectedBase, reason: 'base ($id) $failReason');
      }
    }
  }

  // -- Операции ------------------------------------------------------------

  // ignore: unused_element
  Future<void> opEdit() async {
    final id = book.ids[rng.nextInt(book.ids.length)];
    final json = nextState(id);
    await repo.saveModel(_modelOf(id, json));
    book.applyEdit(id, json);
  }

  // ignore: unused_element
  Future<void> opEditBatch() async {
    final picked = book.ids.toList()..shuffle(rng);
    final batch = <String, Map<String, dynamic>>{};
    for (final id in picked.take(1 + rng.nextInt(3))) {
      batch[id] = nextState(id);
    }
    await repo.saveModels([
      for (final entry in batch.entries) _modelOf(entry.key, entry.value),
    ]);
    batch.forEach(book.applyEdit);
  }

  Future<void> opCycle() => repo.runSyncForTest();

  Future<void> opDenyCycle() async {
    // Отказ прав детерминирован только без чужих транзакций (иначе круги
    // коллизии уходят в ребейз/stale - это покрытие remote-change).
    final denied = book.remoteAhead.isEmpty;
    if (!denied) {
      await opCycle();
      bookCycle(denied: false, unavailable: false);
      return;
    }
    remoteA.throwOnSave = RemoteStorageWriteCollision('denied', 409);
    try {
      await repo.runSyncForTest();
    } finally {
      remoteA.throwOnSave = null;
    }
    bookCycle(denied: true, unavailable: false);
  }

  Future<void> opRemoteChange() async {
    // Чужая транзакция поверх головы реестра me + модель на «сервере»:
    // следующий цикл с me в пачке классифицирует коллизию.
    version++;
    final remoteName = 'remote-v$version';
    final prior = book.base['me'] ?? book.cur['me'];
    final regId = remoteA.registries.keys
        .where((k) => remoteA.registries[k]?.parentId == 'me')
        .firstOrNull;
    if (regId == null || prior == null) {
      // me ещё не синкался: append-only чужой реестр не построить -
      // состояние ляжет моделями «сервера» и доедет входящим чтением.
      remoteA.modelsById['me'] = _modelOf('me', {
        'id': 'me',
        'type': 'User',
        ...?prior,
        'name': remoteName,
      });
      return;
    }
    final head = remoteA.registries[regId]!;
    head.addNewTransaction(Transaction.next(
      head.lastTransaction,
      'other-session',
      'remote change of name',
      'change',
      ['me'],
      'path',
    ));
    remoteA.modelsById['me'] = _modelOf('me', {
      'id': 'me',
      'type': 'User',
      ...prior,
      'name': remoteName,
    });
    book.remoteAhead.add('me');
  }

  Future<void> opLockFlipAndRestart() async {
    locked = !locked;
    // Замок - на хранилище 'b' (маршрут d1): 'a' остаётся разблокированным,
    // правки me/u2 уходят частичными окнами. Рестарт: репозиторий новый,
    // очередь исходящих и удалений (память) теряется - R8; маркер
    // перечитывается свежей сессией.
    remoteB.doc[kSchemaMarkerPath] = {
      'version':
          locked ? kStorageProtocolVersion + 1 : kStorageProtocolVersion,
    };
    _spawnRepo();
    book.queued.clear();
    book.pendingDeletes.clear();
    book.requested.clear();
  }

  // -- Книга цикла ----------------------------------------------------------


  /// Книга одного цикла: удаления, затем фаза записи (hold/denied/rebase/
  /// success и ЗАКРЫТИЕ окна), затем входящее чтение. Вызывается после
  /// реального цикла - состояния на границах операций совпадают.
  ///
  /// Закрытие окна: частичное (есть залоченные в очереди) - confirm пачки
  /// (base := pend только у пачки); полное - clearHistoryQueueHead
  /// глобально (base := pend ?? null у ВСЕХ моделей, строки base без pend
  /// снимаются - следующая правка переснимет cur в базу). Hold-ветки
  /// (holdLocked в фаззере; guard/home - тесты C) окно не закрывают.
  void bookCycle({
    required bool denied,
    required bool unavailable,
  }) {
    final deletable = book.pendingDeletes
        .where((id) => routes[id] == 'a' || (routes[id] == 'b' && !locked))
        .toList();
    final heldIds = book.queued.keys
        .where((id) => routes[id] == 'b' && locked)
        .toSet();
    final sendable = book.queued.keys
        .where((id) => routes[id] == 'a' || (routes[id] == 'b' && !locked))
        .toSet();

    // Удаления: маршрутизируемые подтверждаются (I8: строки сняты),
    // залоченные остаются в очереди.
    for (final id in deletable) {
      book.cur[id] = null;
      book.base[id] = null;
      book.pend[id] = null;
      book.pendingDeletes.remove(id);
    }

    final sentIds = sendable;
    final lockedPending = heldIds.isNotEmpty;
    final rebased = sentIds.where(book.remoteAhead.contains).toSet();
    // Правки фикстур всегда меняют name - чужая правка name = неразрешимый
    // merge-конфликт (ребейз с одного поля) для всей пачки.
    final mergeConflict = rebased.isNotEmpty;

    if (denied && !mergeConflict) {
      // denied: откат пачки к базам (pend := old - rollback storeItems),
      // затем закрытие окна ниже поднимет old в base.
      for (final id in sentIds) {
        if (book.cur[id] == null) continue;
        book.cur[id] = book.base[id];
        book.pend[id] = book.base[id];
        book.queued.remove(id);
      }
    } else if (mergeConflict) {
      // Неразрешимый конфликт откатывает ВСЮ пачку; чужая голова me не
      // потреблена - останется до цикла, который отправит me.
      for (final id in sentIds) {
        if (book.cur[id] == null) continue;
        book.cur[id] = book.base[id];
        book.pend[id] = book.base[id];
        book.queued.remove(id);
      }
    } else if (sentIds.isNotEmpty) {
      // Успех (в т.ч. через I5/R6-дополнение): состояние окна пачки -
      // отправленное; чужие головы потреблены ребейзом. Синк ставит id
      // реестра на ОТПРАВЛЯЕМЫЙ экземпляр контейнера - сохранённое
      // состояние несёт registryId.
      for (final id in sentIds) {
        final sent = Map<String, dynamic>.of(book.queued[id]!);
        final storageFake = routes[id] == 'a' ? remoteA : remoteB;
        final regId = storageFake.registries.keys
            .where((k) => storageFake.registries[k]?.parentId == id)
            .firstOrNull;
        if (regId != null) {
          book.registryIds[id] = regId;
          sent['registryId'] = regId;
        }
        book.cur[id] = sent;
        book.pend[id] = sent;
        book.queued.remove(id);
        book.remoteAhead.remove(id);
      }
    }

    // Закрытие окна.
    if (lockedPending) {
      // Частичное окно: confirm пачки - base := pend только у пачки
      // (удержанные строки не трогаются, I6).
      for (final id in sentIds) {
        book.base[id] = book.pend[id] == null ? null : Map.of(book.pend[id]!);
        book.pend[id] = null;
      }
    } else {
      _advanceAll();
    }

    // Входящее чтение: запрошенные и отвеченные применяются (syncedThisTime
    // не перечитывает до следующего запроса). storeItems входящего идёт
    // ПОСЛЕ закрытия окна - ровно applyEdit: с head-строкой база
    // сохраняется (дооконный снимок), без неё базой становится снимок cur.
    for (final id in book.requested) {
      final remote = remoteA.modelsById[id]?.toJson();
      if (remote == null) continue;
      book.applyEdit(id, remote);
    }
    book.requested.clear();
  }

  /// Полное закрытие окна (clearHistoryQueueHead глобален): base :=
  /// pend ?? null у ВСЕХ моделей - строки base без pend снимаются,
  /// следующая правка переснимет cur в базу (A7, case 4).
  void _advanceAll() {
    for (final id in book.ids) {
      book.base[id] = book.pend[id] == null ? null : Map.of(book.pend[id]!);
      book.pend[id] = null;
    }
  }

  // -- Isar -----------------------------------------------------------------

  List<Map<String, Object?>> _isarRows(String id) {
    final isar = (storage as IsarStorage).isar;
    final rows = isar.modelBoxs.where().modelIdEqualTo(id).findAll();
    return [
      for (final r in rows) {'idx': r.historyIdx, 'data': r.modelData},
    ];
  }

  int _isarHead() =>
      (storage as IsarStorage).isar.historyQueueHeadIdxs.get(0)?.value ?? 1;

  String? _rowAt(List<Map<String, Object?>> rows, int idx) {
    for (final r in rows) {
      if (r['idx'] == idx) return _encString(r['data'] as String?);
    }
    return null;
  }
}

Future<void> _waitUntil(
    String reason, bool Function() condition) async {
  for (var i = 0; i < 1000; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('waitUntil timeout: $reason');
}

void main() async {
  late Directory isarDir;
  late IsarStorage isarStorage;

  // Текущий инстанс: resetStorage закрывает его и подменяет свежим -
  // повторный close уже закрытого ловит IsarNotReadyError (флейк группы).
  late IsarStorage currentIsar;

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    isarDir = await Directory.systemTemp.createTemp('kinnee_sync_fuzz');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async =>
          methodCall.method == 'getApplicationDocumentsDirectory'
              ? isarDir.path
              : null,
    );
    if (Platform.isWindows) await Isar.initialize('test/isar_windows_x64.dll');
    if (Platform.isLinux) await Isar.initialize('test/libisar_linux_x64.so');
    if (Platform.isMacOS) await Isar.initialize('test/libisar_macos.dylib');
    isarStorage = IsarStorage();
    await isarStorage.init();
    currentIsar = isarStorage;
  });

  tearDownAll(() {
    currentIsar.isar.close(deleteFromDisk: true);
    isarDir.deleteSync(recursive: true);
  });

  Future<IsarStorage> resetStorage() async {
    await currentIsar.isar.close(deleteFromDisk: true);
    final fresh = IsarStorage();
    await fresh.init();
    currentIsar = fresh;
    return fresh;
  }

  test('partial windows in a row: held base is byte-stable, sent base moves',
      () async {
    // Слабость A7 (ревью 5.4 #215, п. 5): длинная серия частичных окон -
    // прод-форма долгого замка. Строки удержанной d1 байт-в-байт, база
    // отправленного me продвигается на каждом окне.
    final f = _Fuzz(
      seed: 57,
      storage: await resetStorage(),
      onIsar: true,
      ids: const ['me', 'u2', 'd1'],
    );
    await f.start();
    await f.opLockFlipAndRestart(); // 'b' залочено, свежая сессия
    for (var w = 1; w <= 5; w++) {
      final meJson = f.nextState('me');
      await f.repo.saveModel(_modelOf('me', meJson));
      f.book.applyEdit('me', meJson);
      final d1Json = f.nextState('d1');
      await f.repo.saveModel(_modelOf('d1', d1Json));
      f.book.applyEdit('d1', d1Json);
      final d1BaseBefore = jsonEncode(f.book.base['d1']);
      final meBaseBefore = jsonEncode(f.book.base['me']);
      await f.repo.runSyncForTest();
      f.bookCycle(denied: false, unavailable: false);
      await f.assertBook('partial run window $w');
      expect(jsonEncode(f.book.base['me']), isNot(meBaseBefore),
          reason: 'база отправленного me продвинулась в окне $w');
      expect(jsonEncode(f.book.base['d1']), d1BaseBefore,
          reason: 'база удержанной d1 байт-в-байт в окне $w');
      expect(f.remoteA.savedBatches.length, w,
          reason: 'окно $w уехало частичным окном (по одной пачке)');
    }
    // Замок снят - удержанные правки d1 уезжают сами (S10).
    await f.opLockFlipAndRestart();
    await f.repo.runSyncForTest();
    f.bookCycle(denied: false, unavailable: false);
    await f.assertBook('lock released');
    expect(f.repo.outgoingChanges, isEmpty, reason: 'S10: d1 уехала');
  });

  test('F1: incoming-from-remote model is not rolled back by a foreign deny',
      () async {
    final f = _Fuzz(
      seed: 58,
      storage: await resetStorage(),
      onIsar: true,
      ids: const ['me', 'u2', 'd1'],
    );
    await f.start();
    await f.opEdit(); // me синкается: реестр и база
    await f.opCycle();
    f.bookCycle(denied: false, unavailable: false);
    await f.assertBook('F1 setup');

    // Чужое состояние me приезжает входящим чтением (вне пачки).
    await f.opRemoteChange();
    final remoteName = (f.remoteA.modelsById['me'] as User).name;
    f.repo.getModel<Model>('me', f.syncListenerId);
    f.book.requested.add('me');
    await f.repo.runSyncForTest();
    f.bookCycle(denied: false, unavailable: false);
    await f.assertBook('F1 incoming applied');
    expect(f.book.cur['me']!['name'], remoteName);

    // denied по пачке БЕЗ me (правка u2): входящее с remote не откатывается.
    final u2Json = f.nextState('u2');
    await f.repo.saveModel(_modelOf('u2', u2Json));
    f.book.applyEdit('u2', u2Json);
    await f.opDenyCycle();
    // Находка ревью: откат чужой пачки не трогает входящие: cur me
    // остаётся входящим состоянием. u2 уходит первым своим окном
    // (конфликта нет - подтверждается).
    expect((f.storage.getItem(id: 'me') as User).name, remoteName,
        reason: 'входящая с remote не откатывается чужим denied');
    expect((f.storage.getItem(id: 'u2') as User).name,
        (User.fromJson(u2Json)).name,
        reason: 'правка u2 уезжает своим окном без отката');
  });

  test('F2: a confirmed deletion is not resurrected by a foreign deny',
      () async {
    final f = _Fuzz(
      seed: 59,
      storage: await resetStorage(),
      onIsar: true,
      ids: const ['me', 'u2', 'd1'],
    );
    await f.start();
    await f.opEdit(); // me синкается
    await f.opCycle();
    f.bookCycle(denied: false, unavailable: false);
    await f.assertBook('F2 setup');

    // u2 удаляется и подтверждается (строки сняты, I8) при залоченной d1.
    await f.opLockFlipAndRestart();
    f.repo.deleteModel(_modelOf('u2', f.book.cur['u2']!));
    f.book.delete('u2');
    await f.repo.runSyncForTest();
    f.bookCycle(denied: false, unavailable: false);
    await f.assertBook('F2 deletion confirmed');
    expect(f.book.cur['u2'], isNull);
    expect(f.book.base['u2'], isNull);

    // denied по пачке (правка me): мёртвых строк u2 нет - воскресать нечем.
    final meJson = f.nextState('me');
    await f.repo.saveModel(_modelOf('me', meJson));
    f.book.applyEdit('me', meJson);
    await f.opDenyCycle();
    await f.assertBook('F2 foreign deny');
    expect(f.book.cur['u2'], isNull,
        reason: 'находка ревью: удалённая не воскресает по мёртвой строке');
    expect(f.book.cur['me'], f.book.base['me'],
        reason: 'пачка me откатилась к базе');
  });

  test('mesh: envelope with the book base applies like a local edit', () async {
    // «Mesh-конверты с базой»: пир присылает правку с базой-состоянием
    // получателя (правило 4: 3-way, remote выигрывает, applied + очередь),
    // повтор того же состояния - эхо (в очередь не ставится). Кадры
    // уходят прямым push (как в mesh_repository_relay_test.dart).
    final net = MemoryMeshNetwork();
    final storage = _SettingsMemoryLocalStorage();
    final remoteA = _FuzzRemote.withHeadGate(false);
    final meshMain = MeshStorage(
      link: net.bind('main'),
      config: _meshCfg,
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    final meshTwin = MeshStorage(
      link: net.bind('twin'),
      config: _meshCfg,
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    final repo = Repository(
      localStorage: storage,
      remoteStorages: {'a': remoteA},
      mesh: meshMain,
    )..myId = 'me';
    final me = User(id: 'me', name: 'me')..storageKey = 'a';
    await storage.storeItems({me.id: me});
    await repo.setMeshEnabled(true);
    await meshTwin.start('me'); // standalone-пир: без репозитория
    await _waitUntil(
        'mesh started', () => meshMain.isStarted && meshTwin.isStarted);
    final offer = await meshMain.beginPairing(addressHost: 'main');
    final requestFuture = meshMain.pairingRequests.first;
    final confirmFuture = meshTwin.confirmPairing(offer);
    final request = await requestFuture.timeout(const Duration(seconds: 5));
    await meshMain.approvePairing(request.device.deviceId);
    await confirmFuture.timeout(const Duration(seconds: 5));
    await _waitUntil(
        'peers known',
        () =>
            meshMain.peersSnapshot.isNotEmpty &&
            meshTwin.peersSnapshot.isNotEmpty);

    Future<void> pushFrame(
      int seq,
      String ref,
      Map<String, dynamic> model, {
      Map<String, dynamic>? base,
    }) {
      return meshTwin.push(MeshPackageFrame(
        deviceId: meshTwin.ownDeviceId ?? 'twin',
        seq: seq,
        ref: ref,
        edits: [
          {'model': model, if (base != null) 'base': base},
        ],
        deletes: const [],
      ));
    }

    // Правка с базой = состояние получателя (книга): правило 4 -
    // 3-way без конфликта, applied + очередь.
    final baseJson = (storage.getItem(id: me.id) as Model).toJson();
    final v1 = (User(id: 'me', name: 'mesh-v1')..storageKey = 'a').toJson();
    await pushFrame(1, 'm1', v1, base: baseJson);
    await _waitUntil(
        'mesh delivery v1',
        () =>
            jsonEncode((storage.getItem(id: me.id) as Model).toJson()) ==
            jsonEncode(v1));
    expect(repo.outgoingChanges.map((m) => (m as Model).id), contains('me'),
        reason: 'принятая правка стоит в очереди синка');
    expect((storage.historyQueue['me'] as User?)?.name, 'me',
        reason: 'база ребейза - дооконное состояние');

    // Эхо: то же состояние повтором - в очередь не добавляется.
    final queueBefore =
        repo.outgoingChanges.where((m) => (m as Model).id == 'me').length;
    await pushFrame(1, 'm1', v1, base: baseJson); // дедуп по ref
    await pushFrame(2, 'm2', v1, base: baseJson); // эхо по состоянию
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(
      repo.outgoingChanges.where((m) => (m as Model).id == 'me').length,
      queueBefore,
      reason: 'эхо/повтор применяется без постановки в очередь',
    );

    // Цикл синка: mesh-правка уезжает в облако как обычная, база
    // продвигается на отправленное состояние.
    await repo.runSyncForTest();
    expect((remoteA.modelsById['me'] as User).name, 'mesh-v1');
    expect((storage.historyQueue['me'] as User?)?.name, 'mesh-v1',
        reason: 'после подтверждения отправленное - база ребейза');
  });
}
