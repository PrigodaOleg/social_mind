import 'dart:async' show Completer;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';

/// Watchdog и генерационный токен цикла синка (шаг 14, Отклонение 7).
///
/// One-shot операция транспорта, выпущенная в окно замены сокета после
/// реконнекта, может не завершиться никогда. Держатель мьютекса синка без
/// watchdog молча блокировал бы все последующие циклы до конца сессии:
/// ни 'Sync deferred', ни 'Sync completed', пачка не уезжает (ферма,
/// iOS-симулятор, 20.12.2026). Watchdog прерывает зависший цикл
/// ('watchdog' -> ретрай), мьютекс освобождается, следующий цикл доставляет;
/// поздно завершившийся «зомби» выходит по генерационному токену
/// ([Repository.syncWithRemoteStorage] не трогает очередь нового цикла).

/// Транспорт, зависающий на подтверждении записи: гейт готовности пройден,
/// а ответ сервера не приходит, пока тест не откроет гейт вызова.
class _HangOnWriteRemoteStorage extends RemoteStorage {
  final _gates = <Completer<void>>[];
  final _preReleased = <int>{};
  int saveItemsCalls = 0;

  /// Завершает ожидание вызова [index] (0-based) успешной записью;
  /// для ещё не начавшегося вызова помечает его независающим.
  void releaseCall(int index) {
    if (index < _gates.length) {
      _gates[index].complete();
    } else {
      _preReleased.add(index);
    }
  }

  @override
  bool get canReadRegistries => true;

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    final call = saveItemsCalls++;
    if (_preReleased.contains(call)) return items.length;
    final gate = Completer<void>();
    _gates.add(gate);
    await gate.future;
    return items.length;
  }
}

Repository _repo(_HangOnWriteRemoteStorage remote) {
  final repo = Repository(
    localStorage: MemoryLocalStorage()..seed([User(id: 'me', name: 'me')]),
    remoteStorages: {'rs': remote},
  )..myId = 'me';
  repo.knownRemoteStorages.clear();
  // Настоящий watchdog - 120 с: тесты гоняют циклы с коротким.
  repo.syncCycleWatchdog = const Duration(milliseconds: 500);
  return repo;
}

void main() {
  test(
    'watchdog releases the mutex when a cycle hangs on transport write',
    () async {
      final remote = _HangOnWriteRemoteStorage();
      final repo = _repo(remote);

      // Правка в очереди, цикл завис на подтверждении записи.
      await repo.saveModel(User(id: 'me', name: 'me'), null, false);
      await repo.runSyncForTest().timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            fail('watchdog did not interrupt the cycle: mutex still held'),
      );
      expect(remote.saveItemsCalls, 1);
      expect(repo.outgoingChanges, isNotEmpty);

      // Транспорт ожил: следующий цикл проходит без вечного busy-wait
      // на мьютексе и доставляет пачку.
      remote.releaseCall(0);
      remote.releaseCall(1);
      await repo.runSyncForTest().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('mutex was not released by the watchdog'),
      );
      expect(remote.saveItemsCalls, 2);
      expect(repo.outgoingChanges, isEmpty);
    },
  );

  test('a late zombie cycle does not confirm the batch of a newer cycle',
      () async {
    final remote = _HangOnWriteRemoteStorage();
    final repo = _repo(remote);

    await repo.saveModel(User(id: 'me', name: 'me'), null, false);
    // Цикл 1: watchdog прерывает зависшую запись, зомби остаётся на гейте.
    await repo.runSyncForTest();
    expect(remote.saveItemsCalls, 1);

    // Цикл 2 занимает мьютекс и тоже доходит до транспорта.
    final second = repo.runSyncForTest();
    final watchDeadline = DateTime.now().add(const Duration(seconds: 5));
    while (remote.saveItemsCalls < 2) {
      if (DateTime.now().isAfter(watchDeadline)) {
        fail('second cycle never reached the transport');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    // Зомби цикла 1 завершается, пока мьютексом владеет цикл 2: по
    // генерационному токену он выходит, не подтверждая очередь.
    remote.releaseCall(0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(repo.outgoingChanges, isNotEmpty);

    // Цикл 2 доставляет пачку штатно.
    remote.releaseCall(1);
    await second.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('second cycle hung'),
    );
    expect(remote.saveItemsCalls, 2);
    expect(repo.outgoingChanges, isEmpty);
  });
}
