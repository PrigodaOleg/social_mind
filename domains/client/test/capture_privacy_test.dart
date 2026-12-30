import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/notifications/push_intent_publisher.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

// # Приватность мысли (шаг 16, сторож): у RawThought НЕТ примесей
// Schedulable/ContextStateNode - экспонирование и пуш-инты её не видят.
// Дизайн 16 (4.4): «Экспонирование/пуши: тип без примесей -> ни копий,
// ни интентов; домен isPersonal - вторая страховка. Сторож-тест».
//
// Мок-хранилища - стиль exposition_test.dart / push_intent_publisher_test.dart:
// Repository без удаленных хранилищ, исходящие модели подставляются
// слушателем напрямую.

class _MemoryLocalStorage extends LocalStorage {
  final Map<String, dynamic> store = {};

  /// id моделей, записанных storeItems/storeItem после последнего сброса:
  /// экспонирование пишет копии отдельными сохранениями - по списку видно,
  /// что запись мысли не породила лишних моделей.
  final List<String> written = [];

  void resetWritten() => written.clear();

  @override
  Uint8List? getImage(String id) => null;

  @override
  dynamic getItem({required String id}) => store[id];

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    items.forEach((id, item) {
      if (item is Model) {
        written.add(id);
        store[id] = item;
      }
    });
    return items.length;
  }

  @override
  String? getUserId() => 'me';

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) => null;
}

Repository _repo(_MemoryLocalStorage storage) {
  final repo = Repository(localStorage: storage, remoteStorages: {});
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  return repo;
}

void main() {
  test('RawThought без примесей Schedulable/ContextStateNode', () {
    // Тип-страж: примесь сделала бы мысль видимой экспонированию
    // (repository.dart _notifyExposition фильтрует по этим типам).
    expect(RawThought(), isNot(isA<Schedulable>()));
    expect(RawThought(), isNot(isA<ContextStateNode>()));
    expect(ThoughtInbox(), isNot(isA<Schedulable>()));
    expect(ThoughtInbox(), isNot(isA<ContextStateNode>()));
  });

  test('запись мысли в общий домен не порождает копий экспонирования',
      () async {
    final storage = _MemoryLocalStorage();
    final repo = _repo(storage);

    // Общий (не личный) домен с партнером - в нем экспонирование работает:
    // контрольный шаг доказывает, что станок в этой сборке крутится.
    final domain = Domain(originatorId: 'me', title: 'shared')
      ..participantsIds.addAll(['me', 'u2']);
    final me = repo.me;
    me.link(to: domain);
    domain.link(from: me);
    await repo.saveModels([domain, me]);

    // Контроль: сохранение пользователя пишет копию профиля в домен.
    final copiesBefore = storage.written.toSet();
    await repo.saveModel(repo.me);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final profileCopies = storage.written
        .skip(copiesBefore.length)
        .where((id) => storage.store[id] is MemberProfile)
        .toList();
    expect(profileCopies, isNotEmpty,
        reason: 'контроль: экспонирование в сборке работает');

    // Мысль в контейнере ТОГО ЖЕ общего домена: копий не порождает.
    final inbox = ThoughtInbox(id: ThoughtInbox.idFor(domain.id));
    domain.link(to: inbox);
    inbox.link(from: domain);
    final thought = RawThought(
      source: RawThought.sourceVoice,
      status: RawThought.statusRawAudio,
      createdAt: DateTime.utc(2026, 12, 30),
      audioPath: 'thoughts/x.wav',
    );
    inbox.link(to: thought);
    thought.link(from: inbox);

    storage.resetWritten();
    await repo.saveModels([inbox, thought]);
    // Микрозадача экспонирования успевает отработать (два захода event loop).
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // Записалось ровно то, что сохранили: ни MemberProfile, ни копий «Занят».
    final writtenModels = storage.written.map((id) => storage.store[id]).toList();
    expect(writtenModels.whereType<MemberProfile>(), isEmpty);
    expect(
      writtenModels.whereType<Task>().where((t) => t.isExpositionCopy),
      isEmpty,
      reason: 'копия «Занят» из мысли не может появиться: мысль - не Schedulable',
    );
    expect(storage.store[thought.id], isA<RawThought>());
  });

  test('мысль не порождает push-интертов', () async {
    final storage = _MemoryLocalStorage();
    final remote = _RecordingRemote();
    final repo = Repository(localStorage: storage, remoteStorages: {'remote1': remote});
    repo.me = User(id: 'me', name: 'me');

    final publisher = PushIntentPublisher(repo);
    final thought = RawThought(
      source: RawThought.sourceVoice,
      status: RawThought.statusRawAudio,
    );
    // Контракт addOutgoingSyncListener: исходящие модели подставляются
    // напрямую (как в push_intent_publisher_test.dart).
    repo.outgoingSyncListeners.values.first.call([thought]);
    await Future<void>.delayed(Duration.zero);

    expect(
      remote.saved.keys.where((path) => path.startsWith('push_intents/')),
      isEmpty,
      reason: 'интерпретаторов RawThought нет - интентов быть не должно',
    );
    publisher.dispose();
  });
}

class _RecordingRemote extends RemoteStorage {
  final saved = <String, Map<String, dynamic>>{};

  @override
  Future<bool> saveRaw(String path, Map<String, dynamic> json,
      {bool merge = false}) async {
    saved[path] = json;
    return true;
  }
}
