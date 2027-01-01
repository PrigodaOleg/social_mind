// Интеграция mesh с репозиторием (шаг 51, PR 3): два Repository на
// memory-линке, у A - фейковое облако, B - устройство без интернета.
//
// Релея (D4): A подтверждает запись облаком -> объявляет головы -> B читает
// хвост и модели ИЗ A -> данные появляются у B без сети.
// Пересылка (D4): офлайн-правка B уходит пиру напрямую -> A принимает
// (состояние равно базе) -> облако A подтверждает.
// Приём пакета (PR 4, правила 2.5): повтор/эхо отсекаются; расхождение
// с базой и своя правка - полевой 3-way ребейз; конфликт одного поля -
// остаётся своё получателя (правило 3), слушатели конфликта уведомляются.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

import 'testing/memory_local_storage.dart';

const _cfg = MeshStorageConfig(
  pushTimeout: Duration(seconds: 5),
  handshakeTimeout: Duration(seconds: 3),
  connectTimeout: Duration(seconds: 3),
  pairingApprovalTimeout: Duration(seconds: 5),
);

/// Фейковый облако-транспорт: сохраняет всё, что ему отдали (подтверждение
/// записи сервером), и отвечает на чтения. `fail = true` - сеть недоступна
/// (ветка отложенного цикла: пересылка по mesh).
class _FakeCloud extends RemoteStorage {
  bool fail = false;
  final lastModels = <String, Model>{};
  final lastRegistries = <String, Registry>{};

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    if (fail) {
      throw const RemoteStorageUnavailable('offline');
    }
    for (final item in items.values) {
      if (item is Registry) {
        lastRegistries[item.id!] = item.copyWith();
      } else if (item is Model) {
        lastModels[item.id] = item;
      }
    }
    return items.length;
  }
}

class _SettingsMemoryStorage extends MemoryLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    userSettings[userId] = settings;
  }
}

class _RelayFixture {
  final net = MemoryMeshNetwork();
  final cloud = _FakeCloud();
  late final _SettingsMemoryStorage storageA;
  late final _SettingsMemoryStorage storageB;
  late final Repository repoA;
  late final Repository repoB;

  _RelayFixture() {
    final meshA = MeshStorage(
      link: net.bind('a'),
      config: _cfg,
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    final meshB = MeshStorage(
      link: net.bind('b'),
      config: _cfg,
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    storageA = _SettingsMemoryStorage();
    storageB = _SettingsMemoryStorage();
    // A - устройство с облаком, B - без интернета (нет remoteStorages).
    repoA = Repository(
      localStorage: storageA,
      remoteStorages: {'rs': cloud},
      mesh: meshA,
    );
    repoB = Repository(localStorage: storageB, mesh: meshB);
    repoA.knownRemoteStorages.clear();
    repoB.knownRemoteStorages.clear();
    final meA = User(id: 'u1', name: 'Маша');
    final meB = User(id: 'u1', name: 'Маша');
    storageA.modelsMap['u1'] = meA;
    storageB.modelsMap['u1'] = meB;
    repoA.myId = 'u1';
    repoB.myId = 'u1';
  }

  Future<void> pair() async {
    await repoA.setMeshEnabled(true);
    await repoB.setMeshEnabled(true);
    await _waitStarted(repoA.mesh!);
    await _waitStarted(repoB.mesh!);
    final offer = await repoA.mesh!.beginPairing(addressHost: 'a');
    final requestFuture = repoA.mesh!.pairingRequests.first;
    final confirmFuture = repoB.mesh!.confirmPairing(offer);
    final request = await requestFuture.timeout(const Duration(seconds: 5));
    await repoA.mesh!.approvePairing(request.device.deviceId);
    await confirmFuture.timeout(const Duration(seconds: 5));
    await _waitReady(repoA.mesh!);
    await _waitReady(repoB.mesh!);
  }

  /// Предусловие общих тестов: домен создан на A, подтверждён облаком и
  /// доехал до B по релею (состояния обеих сторон равны).
  Future<Domain> seedSharedDomain() async {
    final meA = storageA.modelsMap['u1'] as User;
    final domain = Domain(
      id: 'dom',
      title: 'Семья',
      originatorId: 'u1',
      participantsIds: const ['u1'],
    );
    domain.link(from: meA);
    meA.link(to: domain);
    await repoA.saveModels([meA, domain], null, false);
    await repoA.runSyncForTest();
    expect(cloud.lastModels['dom'], isNotNull,
        reason: 'предусловие: облако подтвердило запись A');
    await _waitUntil(
      'B did not receive the domain over mesh',
      () => storageB.getItem(id: 'dom') is Domain,
    );
    return domain;
  }

  Future<void> dispose() async {
    await repoA.mesh?.dispose();
    await repoB.mesh?.dispose();
  }
}

Future<void> _waitStarted(MeshStorage mesh) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!mesh.isStarted) {
    if (DateTime.now().isAfter(deadline)) fail('mesh did not start');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _waitReady(MeshStorage mesh) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!mesh.hasReadyPeer) {
    if (DateTime.now().isAfter(deadline)) fail('peer did not become ready');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Ждёт [condition] до дедлайна (входящий конвейер асинхронный).
Future<void> _waitUntil(String reason, bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('релея: подтверждённое облаком доезжает до пира без интернета',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      // A создаёт домен и подтверждает облаком.
      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();
      expect(f.cloud.lastModels['dom'], isNotNull,
          reason: 'предусловие: облако подтвердило запись A');

      // Релея: B (без сети) получает хвост и модели из A по mesh.
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );
      final received = f.storageB.getItem(id: 'dom') as Domain;
      expect(received.title, 'Семья');
      // Строки реестра тоже приняты: голова B продолжает цепочку A.
      await _waitUntil(
        'B did not receive the registry rows',
        () => f.storageB.registriesMap.values
            .any((r) => r.parentId == 'u1'),
      );
      expect(f.storageB.registriesMap.values.where((r) => r.parentId == 'u1'),
          isNotEmpty);
    } finally {
      await f.dispose();
    }
  });

  test('пересылка: офлайн-правка B уходит пиру и подтверждается облаком A',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      // A создаёт домен и подтверждает облаком.
      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();

      // B получает домен по релею (оба состояния теперь равны).
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );

      // B правит домен офлайн: очередь B не уходит в облако (его нет) -
      // правка уходит пиру напрямую.
      final localB = f.storageB.getItem(id: 'dom') as Domain;
      final renamed = localB.copyWith(title: 'Родня');
      await f.repoB.saveModel(renamed, null, false);
      await f.repoB.runSyncForTest();

      // A принимает пакет пересылки (состояние равно базе) и ставит в свою
      // очередь; облако подтверждает.
      await _waitUntil(
        'A did not accept the forwarded edit',
        () =>
            (f.storageA.getItem(id: 'dom') as Domain?)?.title == 'Родня',
      );
      expect(
        f.repoB.outgoingChanges.whereType<Domain>().any((d) => d.id == 'dom'),
        isTrue,
        reason: 'mesh не подтверждает: очередь B держит правку до облака (D4)',
      );
      await f.repoA.runSyncForTest();
      expect((f.cloud.lastModels['dom'] as Domain?)?.title, 'Родня',
          reason: 'облако подтверждает пересланную правку');
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: повтор и эхо отсекаются, очередь не дублируется',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );

      // B отправляет пакет с СОСТОЯНИЕМ, равным локальному у A (эхо):
      // пакет применяется без постановки в очередь.
      final localB = f.storageB.getItem(id: 'dom') as Domain;
      final beforeQueues =
          f.repoA.outgoingChanges.whereType<Domain>().length;
      final meshB = f.repoB.mesh!;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'echo-1',
        edits: [
          {'model': localB.toJson()},
        ],
        deletes: const [],
      ));
      expect(
        f.repoA.outgoingChanges.whereType<Domain>().length,
        beforeQueues,
        reason: 'эхо не ставится в очередь',
      );

      // Повтор того же пакета (тот же ref) - дедуп по ref (2.5).
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'echo-1',
        edits: [
          {'model': localB.toJson()},
        ],
        deletes: const [],
      ));
      expect(
        f.repoA.outgoingChanges.whereType<Domain>().length,
        beforeQueues,
      );
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: конфликт поля при своей правке - остаётся своё (правило 3)',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );

      // A сам правит домен (локальная правка в очереди), B правит ОНО ЖЕ
      // ПОЛЕ офлайн: правило 3 - 3-way, одно поле изменили обе стороны
      // по-разному - на получателе остаётся своё, пакет принимается без
      // отказа (доедет облаком), слушатели конфликта уведомляются.
      final localA = f.storageA.getItem(id: 'dom') as Domain;
      await f.repoA.saveModel(localA.copyWith(title: 'А-правка'), null, false);

      var conflictReported = false;
      final conflictListenerId = f.repoA.addSyncListener(
        (id, item) {},
        (localItems, remoteItems) => conflictReported = true,
      );
      // Слушатель конфликта получает только модели, на которые подписан
      // (тот же конвейер, что у конфликта облака).
      f.repoA.subscribeToSync('dom', conflictListenerId);

      final localB = f.storageB.getItem(id: 'dom') as Domain;
      final meshB = f.repoB.mesh!;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 2,
        ref: 'diverged-1',
        edits: [
          {
            'model': localB.copyWith(title: 'B-правка').toJson(),
            'base': localB.toJson(),
          },
        ],
        deletes: const [],
      ));
      expect(
        (f.storageA.getItem(id: 'dom') as Domain).title,
        'А-правка',
        reason: 'конфликт поля: остаётся своё (правило 3)',
      );
      expect(conflictReported, isTrue,
          reason: 'слушатели конфликта уведомляются (правило 3)');
      expect(
        f.repoA.outgoingChanges.whereType<Domain>().any((d) => d.id == 'dom'),
        isTrue,
        reason: 'своя правка A остаётся в очереди',
      );
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: разные поля у обеих сторон - 3-way сливает оба изменения',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();
      final domain = await f.seedSharedDomain();

      // A уходит офлайн и правит title (база v1, у обоих одинаковая).
      f.cloud.fail = true;
      final aEdit = (f.storageA.getItem(id: 'dom') as Domain)
          .copyWith(title: 'Т-А');
      await f.repoA.saveModel(aEdit, null, false);
      await f.repoA.runSyncForTest();
      expect(f.repoA.outgoingChanges, isNotEmpty,
          reason: 'предусловие: облако отложило пачку A');

      // A принимает правку B по description правилом 3 (у A своя правка):
      // B правила ДРУГОЕ поле от той же базы v1 - merge успешен, оба
      // изменения выживают.
      final bEdit = domain.copyWith(description: 'д-Б');
      final meshB = f.repoB.mesh!;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'merge-1',
        edits: [
          {'model': bEdit.toJson(), 'base': domain.toJson()},
        ],
        deletes: const [],
      ));
      await _waitUntil(
        'A did not apply the merged edit',
        () => (f.storageA.getItem(id: 'dom') as Domain?)?.description == 'д-Б',
      );
      final mergedA = f.storageA.getItem(id: 'dom') as Domain;
      expect(mergedA.title, 'Т-А', reason: 'поле A выжило');
      expect(mergedA.description, 'д-Б', reason: 'поле B доехало');

      // И отправляется в облако следующим циклом A (merge заменяет пачку).
      f.cloud.fail = false;
      await f.repoA.runSyncForTest();
      expect(
        (f.cloud.lastModels['dom'] as Domain?)?.description,
        'д-Б',
        reason: 'облако получает слитое состояние',
      );
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: подтверждённое новее у получателя - правило 4',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();
      final domain = await f.seedSharedDomain();

      // У B появилось ПОДТВЕРЖДЁННОЕ новее состояние (ленивое чтение облака
      // пишет в Isar мимо очереди): description изменён, ожидающей правки
      // у B нет.
      final confirmed = domain.copyWith(description: 'Новое описание');
      await f.storageB.storeItems({confirmed.id: confirmed});

      // A офлайн правит title от базы v1: состояние B != базе, правило 4 -
      // 3-way (local - приславший, remote - подтверждённое), конфликта
      // полей нет - сливаются оба изменения.
      f.cloud.fail = true;
      final aEdit = domain.copyWith(title: 'Офлайн-заголовок');
      await f.repoA.saveModel(aEdit, null, false);
      await f.repoA.runSyncForTest();

      await _waitUntil(
        'B did not apply the rule-4 merge',
        () => (f.storageB.getItem(id: 'dom') as Domain?)?.title ==
            'Офлайн-заголовок',
      );
      final mergedB = f.storageB.getItem(id: 'dom') as Domain;
      expect(mergedB.title, 'Офлайн-заголовок', reason: 'правка A доехала');
      expect(mergedB.description, 'Новое описание',
          reason: 'подтверждённое поле B сохранилось');
      expect(
        f.repoB.outgoingChanges
            .whereType<Domain>()
            .any((d) => d.title == 'Офлайн-заголовок'),
        isTrue,
        reason: 'слияние встало в очередь B - подтверждает облако',
      );
    } finally {
      await f.dispose();
    }
  });

  test('пересылка: кластер, созданный офлайн, доезжает с базой создания '
      '(правила 2/5)', () async {
    final f = _RelayFixture();
    try {
      await f.pair();
      await f.seedSharedDomain();

      // A офлайн создаёт НОВЫЙ домен и список задач в нём (пачка: me +
      // dom2 + tl2). Облачный цикл A откладывается - пачка уходит пирам.
      f.cloud.fail = true;
      final meA = f.storageA.modelsMap['u1'] as User;
      final dom2 = Domain(
        id: 'dom2',
        title: 'Дача',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      dom2.link(from: meA);
      meA.link(to: dom2);
      final tl2 = TaskList(id: 'tl2', title: 'Список');
      tl2.link(from: dom2);
      await f.repoA.saveModels([meA, dom2, tl2], null, false);
      await f.repoA.runSyncForTest();

      // B применяет пакет: dom2 (родитель me известен), затем tl2 (родитель
      // dom2 применён тем же пакетом) - внутрипакетные цепочки работают.
      await _waitUntil(
        'B did not receive the offline cluster over mesh',
        () => f.storageB.getItem(id: 'dom2') is Domain &&
            f.storageB.getItem(id: 'tl2') is TaskList,
      );
      expect((f.storageB.getItem(id: 'dom2') as Domain).title, 'Дача');
      // Очередь B держит принятое до подтверждения облаком (D4).
      final queuedIds = f.repoB.outgoingChanges.map((m) => m.id as String);
      expect(queuedIds, containsAll(['dom2', 'tl2']));

      // Правило 8: принятое от A не переотправляется ему обратно.
      final atA = <MeshPackageFrame>[];
      final sub = f.repoA.mesh!.packages.listen(atA.add);
      await f.repoB.runSyncForTest();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(atA, isEmpty,
          reason: 'эхо: B не переотправляет A его же правки');
      await sub.cancel();
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: модель-сирота без известного родителя не применяется '
      '(правило 5)', () async {
    final f = _RelayFixture();
    try {
      await f.pair();
      await f.seedSharedDomain();

      // Задача с НЕИЗВЕСТНЫМ получателю родителем (список ещё не доехал):
      // применить нельзя - не маршрутизировать ни в облако, ни в UI.
      final orphan = Task(id: 'orphan', title: 'Сирота', originatorId: 'u1');
      orphan.parents['unknown-list'] = 'TaskList';
      final meshB = f.repoB.mesh!;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'orphan-1',
        edits: [
          {'model': orphan.toJson()},
        ],
        deletes: const [],
      ));
      expect(f.storageB.getItem(id: 'orphan'), isNull,
          reason: 'сирота не применяется (правило 5)');
      expect(
        f.repoB.outgoingChanges.map((m) => m.id),
        isNot(contains('orphan')),
      );
      // Пакет с сиротой не роняет сессию: обычная правка после него
      // применяется.
      final domain = f.storageB.getItem(id: 'dom') as Domain;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 2,
        ref: 'after-orphan',
        edits: [
          {
            'model': domain.copyWith(title: 'Год спустя').toJson(),
            'base': domain.toJson(),
          },
        ],
        deletes: const [],
      ));
      await _waitUntil(
        'A did not apply the edit after the orphan package',
        () => (f.storageA.getItem(id: 'dom') as Domain?)?.title == 'Год спустя',
      );
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: известная модель без базы пропускается (доедет облаком)',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();
      final domain = await f.seedSharedDomain();

      // Правка без базы: у A очередь была откачена, база потеряна -
      // получатель не может сравнить состояния, модель пропускается
      // (не отказ пакета: остальное содержимое применяется).
      final blindEdit = domain.copyWith(title: 'Без базы');
      final meshB = f.repoB.mesh!;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'no-base-1',
        edits: [
          {'model': blindEdit.toJson()},
        ],
        deletes: const [],
      ));
      expect((f.storageA.getItem(id: 'dom') as Domain).title, 'Семья',
          reason: 'правка без базы не применяется');
      expect(
        f.repoA.outgoingChanges.whereType<Domain>(),
        isEmpty,
        reason: 'и не ставится в очередь',
      );
    } finally {
      await f.dispose();
    }
  });
}
