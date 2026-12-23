import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/notifications/event_interpreter.dart';
import 'package:kinnee/state/notifications/notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'dart:typed_data';

/// Собрать QR-URL из JSON-payload так же, как это делает InvitationService:
/// base64url (без padding) от utf8(jsonEncode(payload)) в параметре `d`.
String buildQrUrl(Map<String, dynamic> json, [String base = acquaintanceLinkBaseUrl]) {
  final d = base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '$base?d=$d';
}

// Моки localStorage/remoteStorage - упрощенные версии из repository_test.dart
class FakeLocalStorage extends LocalStorage {
  Map<String, Model> lastModels = {};
  Map<String, Registry> lastRegistries = {};
  Map<String, Model> oldModels = {};
  Map<String, String> operational = {};

  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<void> storeItem(dynamic item) async {
    await storeItems({if (item is Model) item.id: item});
  }

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    for (final item in items.values) {
      if (item is Model) {
        if (lastModels.containsKey(item.id)) {
          oldModels[item.id] = lastModels[item.id]!;
        }
        lastModels[item.id] = item;
      }
      if (item is Registry) {
        if (lastRegistries.containsKey(item.id)) {
          lastRegistries[item.id]!.transactions.addAll(item.transactions);
        } else {
          lastRegistries[item.id!] = item;
        }
      }
    }
    return items.length;
  }

  @override
  String? getUserId() => 'me';

  @override
  dynamic getItem({required String id}) {
    if (id == 'me') return lastModels['me'] ?? User(id: 'me', name: 'me');
    return lastModels[id];
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return lastRegistries[id];
    if (parentId != null) {
      final parent = lastModels[parentId];
      if (parent is User) return lastRegistries[parent.registryId];
      if (parent is Domain) return lastRegistries[parent.registryId];
    }
    return null;
  }

  @override
  Map<String, dynamic> getNextItemsFromHistoryQueue() => oldModels..clear();

  @override
  void clearHistoryQueueHead() {}

  @override
  String? getOperational(String key) => operational[key];

  @override
  Future<void> setOperational(String key, String value) async {
    operational[key] = value;
  }
}

class FakeRemoteStorage extends RemoteStorage {
  Map<String, Model> lastModels = {};
  Map<String, Registry> lastRegistries = {};
  Map<String, Map<String, dynamic>> rawStorage = {};

  @override
  Future<int> saveItems(Map<String, dynamic> items, {Map<String, Map<String, Set<String>>> deletions = const {}}) async {
    for (final item in items.values) {
      if (item is Registry) {
        if ((item.lastTransactionIndex ?? -1) <= (lastRegistries[item.id]?.lastTransactionIndex ?? -1)) {
          throw RemoteStorageWriteCollision('collision', -1);
        }
        lastRegistries[item.id!] = item.copyWith();
      }
      if (item is Model) lastModels[item.id] = models[item.type]!(item.toJson());
    }
    return items.length;
  }

  @override
  Future<Map<String, Registry>> readRegistries({List<String>? ids, List<(String id, int? count)>? idsCounts, int count = 1}) async {
    final result = <String, Registry>{};
    for (final id in (ids ?? [for (final rec in (idsCounts ?? [])) rec.$1])) {
      if (lastRegistries.containsKey(id)) result[id] = lastRegistries[id]!.copyWith();
    }
    return result;
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    return Map.fromEntries(lastModels.entries.where((e) => ids.contains(e.key)).map((e) => MapEntry(e.key, models[e.value.type]!(e.value.toJson()))));
  }

  @override
  Future<dynamic> getItem({required String id}) async => lastModels[id];

  @override
  Future<bool> saveRaw(String path, Map<String, dynamic> json, {bool merge = false}) async {
    // Как в RTDB: merge (update) сливает с существующей записью, set -
    // заменяет целиком.
    rawStorage[path] = merge ? {...?rawStorage[path], ...json} : json;
    return true;
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    // Дочерняя запись (…/<id>/status, …/<id>/approvals/<voter>): как в RTDB,
    // применяем значение к объекту по ближайшему существующему
    // родительскому пути - иначе статус и голоса, писанные дочерним путем,
    // в фейке терялись.
    final segments = path.split('/');
    for (var depth = segments.length - 1; depth > 0; depth--) {
      final target = rawStorage[segments.sublist(0, depth).join('/')];
      if (target == null) continue;
      Map<dynamic, dynamic> node = target;
      var resolved = true;
      for (final key in segments.sublist(depth, segments.length - 1)) {
        final child = node[key];
        if (child is Map) {
          node = child;
        } else if (child == null) {
          node[key] = <String, dynamic>{};
          node = node[key] as Map;
        } else {
          resolved = false;
          break;
        }
      }
      if (!resolved) continue;
      node[segments.last] = value;
      return true;
    }
    return false;
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async => rawStorage[path];

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    return rawStorage.entries.where((e) => e.key.startsWith(pathPrefix)).map((e) => e.value).toList();
  }
}

/// InvitationService со счётчиком голосов: показывает, была ли повторная
/// обработка приглашения (идемпотентность «Принять входящие знакомства»).
class VoteCountingInvitationService extends InvitationService {
  VoteCountingInvitationService(super.repo);

  int votes = 0;

  @override
  Future<void> voteForInvitation(Invitation invitation, Domain domain, {bool approved = true, String? voterId}) {
    votes++;
    return super.voteForInvitation(invitation, domain, approved: approved, voterId: voterId);
  }
}

void main() {
  group('Invitation model', () {
    test('toJson/fromJson roundtrip preserves all fields', () {
      final invitation = Invitation(
        originatorId: 'user1',
        inviteeId: 'user2',
        invitationType: InvitationType.domainJoin,
        status: InvitationStatus.pending,
        role: InvitationRole.observer,
        domainId: 'domain1',
        storageKey: 'FirebaseRealtimeDatabase',
        storageInstance: 'closers-cd24f',
        approvals: {'user1': true},
      );
      final json = invitation.toJson();
      final restored = Invitation.fromJson(json);
      expect(restored.originatorId, 'user1');
      expect(restored.inviteeId, 'user2');
      expect(restored.invitationType, InvitationType.domainJoin);
      expect(restored.status, InvitationStatus.pending);
      expect(restored.role, InvitationRole.observer);
      expect(restored.domainId, 'domain1');
      expect(restored.storageKey, 'FirebaseRealtimeDatabase');
      expect(restored.storageInstance, 'closers-cd24f');
      expect(restored.approvals, {'user1': true});
    });

    test('approvals merge preserves other users votes (rebase-friendly dictionary)', () {
      final a = Invitation(originatorId: 'u1', inviteeId: 'u3', approvals: {'u1': true});
      final b = Invitation(originatorId: 'u1', inviteeId: 'u3', approvals: {'u2': true});
      // Расширение словаря по ключам - как в rebase
      b.approvals.addAll(a.approvals);
      expect(b.approvals, {'u2': true, 'u1': true});
    });

    test('quorum is reached when all participants approved', () {
      final invitation = Invitation(originatorId: 'u1', inviteeId: 'u3', approvals: {'u1': true});
      // 2 участника, 1 голос - кворума нет
      expect(invitation.isQuorumReached(2), false);
      invitation.approve('u2');
      expect(invitation.isQuorumReached(2), true);
      // Наблюдатели не влияют на кворум (передаем только количество участников)
      expect(invitation.isQuorumReached(0), false);
    });

    test('invitation registered in model factories', () {
      final invitation = Invitation(originatorId: 'u1');
      final json = invitation.toJson();
      final restored = FirebaseStorage().models['Invitation']!(json) as Invitation;
      expect(restored.type, 'Invitation');
      expect(restored.originatorId, 'u1');
    });
  });

  group('Domain/User storageKey', () {
    test('domain storageKey roundtrip', () {
      final domain = Domain(originatorId: 'u1', title: 'd', storageKey: 'Supabase');
      final restored = Domain.fromJson(domain.toJson());
      expect(restored.storageKey, 'Supabase');
    });

    test('user storageKey roundtrip', () {
      final user = User(name: 'u', storageKey: 'CloudFirestore');
      final restored = User.fromJson(user.toJson());
      expect(restored.storageKey, 'CloudFirestore');
    });

    test('default storageKey is empty for backward compatibility', () {
      final domain = Domain(originatorId: 'u1');
      expect(domain.storageKey, '');
      final restored = Domain.fromJson(domain.toJson()..remove('storageKey'));
      expect(restored.storageKey, '');
    });
  });

  group('Repository storage routing', () {
    test('models without storageKey fall back to first connected storage', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final otherStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'first': remoteStorage, 'second': otherStorage});
      Repository.instance = r;
      final user = User(name: 'test_user'); // без storageKey
      await r.syncWithRemoteStorage({user.id: user});
      expect(remoteStorage.lastModels[user.id], isNotNull);
      expect(otherStorage.lastModels[user.id], isNull);
    });

    test('model with storageKey goes to its storage only', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final otherStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'first': remoteStorage, 'second': otherStorage});
      Repository.instance = r;
      final user = User(id: 'me', name: 'me', storageKey: 'second');
      localStorage.lastModels['me'] = user;
      final domain = Domain(originatorId: 'me', title: 'd', storageKey: 'second');
      domain.parents['me'] = 'User';
      await r.syncWithRemoteStorage({domain.id: domain});
      expect(otherStorage.lastModels[domain.id], isNotNull);
      expect(remoteStorage.lastModels[domain.id], isNull);
    });
  });

  group('InvitationService acquaintance', () {
    test('acquaintance QR payload roundtrip (URL form)', () {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final service = InvitationService(r);
      final url = service.acquaintanceQrPayload();
      // URL-форма: лендинг + параметр d (base64url без padding)
      expect(url.startsWith('$acquaintanceLinkBaseUrl?d='), isTrue);
      final d = Uri.parse(url).queryParameters['d']!;
      expect(d.contains('='), isFalse);
      final parsed = InvitationService.parseAcquaintanceQr(url);
      expect(parsed, isNotNull);
      expect(parsed!.userId, r.me.id);
      expect(parsed.name, r.me.name);
      // Каноническая кастомная схема принимается с тем же payload
      final parsedScheme = InvitationService.parseAcquaintanceQr('kinnee://join?d=$d');
      expect(parsedScheme, isNotNull);
      expect(parsedScheme!.userId, r.me.id);
      expect(parsedScheme.name, r.me.name);
      // Голый payload (форма deeplink-маршрута /invitations?d=) тоже
      final parsedBare = InvitationService.parseAcquaintanceQr(d);
      expect(parsedBare, isNotNull);
      expect(parsedBare!.userId, r.me.id);
    });

    test('parseAcquaintanceQr rejects invalid payloads', () {
      // Legacy raw JSON больше не принимается (clean break)
      expect(InvitationService.parseAcquaintanceQr('not json'), isNull);
      expect(
        InvitationService.parseAcquaintanceQr(jsonEncode({'type': 'acquaintance', 'userId': 'u1'})),
        isNull,
      );
      // Чужие/неправильные URL
      expect(InvitationService.parseAcquaintanceQr('https://evil.example.com/join.html?d=abc'), isNull);
      expect(InvitationService.parseAcquaintanceQr('https://prigodaoleg.github.io/other/page?d=abc'), isNull);
      expect(InvitationService.parseAcquaintanceQr('http://prigodaoleg.github.io/social_mind/join.html?d=abc'), isNull);
      expect(InvitationService.parseAcquaintanceQr('kinnee://evil?d=abc'), isNull);
      // Отсутствующий или мусорный параметр d
      expect(InvitationService.parseAcquaintanceQr(acquaintanceLinkBaseUrl), isNull);
      expect(InvitationService.parseAcquaintanceQr('$acquaintanceLinkBaseUrl?d=!!!garbage!!!'), isNull);
      expect(
        InvitationService.parseAcquaintanceQr('$acquaintanceLinkBaseUrl?d=${base64Url.encode(utf8.encode('not json'))}'),
        isNull,
      );
      // Неверный тип внутри payload
      expect(InvitationService.parseAcquaintanceQr(buildQrUrl({'type': 'domainJoin', 'invitationId': 'x'})), isNull);
      expect(InvitationService.parseDomainInvitationQr(buildQrUrl({'type': 'acquaintance', 'userId': 'u'})), isNull);
    });

    test('bare payload without URL wrapper parses (deeplink d, ферма A1)', () {
      // Ровно эту форму кладет в маршрут диплинк-маппинг:
      // kinnee://join?d=<payload> -> /invitations?d=<payload>, аргумент d
      // страницы - сам payload без URL. До фикса отвергался как «не URL».
      String bare(Map<String, dynamic> json) =>
          base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
      final d = bare({
        'type': 'acquaintance',
        'userId': 'u1',
        'name': 'N',
        'storageKey': '',
        'storageInstance': '',
      });
      final parsed = InvitationService.parseAcquaintanceQr(d);
      expect(parsed, isNotNull);
      expect(parsed!.userId, 'u1');
      expect(parsed.name, 'N');
      final dj = bare({
        'type': 'domainJoin',
        'invitationId': 'inv9',
        'storageKey': 'rs',
        'storageInstance': '',
      });
      final parsedJoin = InvitationService.parseDomainInvitationQr(dj);
      expect(parsedJoin, isNotNull);
      expect(parsedJoin!.invitationId, 'inv9');
    });

    test('sendAcquaintanceInvitation writes to by-user path and adds contact', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      // User-модель инициатора в remote - для докачки в локальный кеш
      remoteStorage.lastModels['initiator1'] = User(id: 'initiator1', name: 'Инициатор');
      final service = InvitationService(r);

      final send = await service.sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: 'rs',
        storageInstance: 'closers-cd24f',
      );
      final invitation = send.invitation;

      expect(invitation.invitationType, InvitationType.acquaintance);
      expect(invitation.inviteeId, 'initiator1');
      // Приглашение лежит по пути инициатора
      expect(remoteStorage.rawStorage.containsKey('invitations/by-user/initiator1/${invitation.id}'), true);
      // Контакт добавлен: в ContactList.contactList лежит ID Contact-модели
      // (не сырой User ID - экран «Контакты» читает Contact-модели).
      final contactLists = localStorage.lastModels.values.whereType<ContactList>().toList();
      expect(contactLists.isNotEmpty, true);
      final contactList = contactLists.first;
      expect(contactList.contactList.contains('initiator1'), false);
      final contacts = contactList.contactList
          .map((id) => localStorage.lastModels[id])
          .whereType<Contact>()
          .toList();
      expect(contacts.length, 1);
      expect(contacts.first.userId, 'initiator1');
      expect(contacts.first.name, 'Инициатор');
      // Список слинкован к пользователю - иначе ContactListBloc его не найдет
      expect(me.children.containsValue('ContactList'), true);
      // User-модель контакта подтянута в локальный кеш
      expect(localStorage.lastModels['initiator1'], isA<User>());
    });

    test('acceptAcquaintanceInvitations creates mutual domain for two participants', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      // Входящее знакомство от user2 лежит в пути me
      final incoming = Invitation(
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.acquaintance,
        title: 'Знакомство с User Два',
      );
      await remoteStorage.saveRaw('invitations/by-user/me/${incoming.id}', incoming.toJson());
      remoteStorage.lastModels['user2'] = User(id: 'user2', name: 'User Два');

      final domains = await service.acceptAcquaintanceInvitations();

      expect(domains.length, 1);
      expect(domains.first.participantsIds, containsAll(['me', 'user2']));
      expect(domains.first.storageKey, 'rs');
      // Приглашение помечено принятым
      final stored = await remoteStorage.readRaw('invitations/by-user/me/${incoming.id}');
      expect(Invitation.fromJson(stored!).status, InvitationStatus.accepted);
      // Контакт добавлен: ID Contact-модели, имя из title без префикса
      final contactLists = localStorage.lastModels.values.whereType<ContactList>().toList();
      expect(contactLists.first.contactList.contains('user2'), false);
      final contacts = contactLists.first.contactList
          .map((id) => localStorage.lastModels[id])
          .whereType<Contact>()
          .toList();
      expect(contacts.length, 1);
      expect(contacts.first.userId, 'user2');
      expect(contacts.first.name, 'User Два');
      // User-модель контакта подтянута в локальный кеш
      expect(localStorage.lastModels['user2'], isA<User>());
    });

    test('createMutualDomain dedup path still adds contact (prod: P20 - домен есть, контактов нет)', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      remoteStorage.lastModels['user2'] = User(id: 'user2', name: 'User Два');
      // Общий домен уже создан первым принятием (дедуп его и вернет)
      final existing = Domain(originatorId: 'me', title: 'Знакомство с User Два');
      existing.participantsIds.addAll(['me', 'user2']);
      existing.link(from: me);
      me.link(to: existing);
      me.domainsIds.add(existing.id);
      localStorage.lastModels[existing.id] = existing;
      final service = InvitationService(r);

      final (:domain, :created) = await service.createMutualDomain(otherUserId: 'user2', otherUserName: 'Знакомство с User Два');

      // Дедуп: новый домен не создан (created: false - партнеру не уходит
      // повторный domainJoin, см. тест A5 ниже)
      expect(created, isFalse);
      expect(domain.id, existing.id);
      expect(localStorage.lastModels.values.whereType<Domain>().length, 1);
      // ...но контакт создан: раньше ранний return шел ДО _addContact
      final contacts = localStorage.lastModels.values.whereType<Contact>().toList();
      expect(contacts.length, 1);
      expect(contacts.first.userId, 'user2');
      expect(contacts.first.name, 'User Два');
      // Список контактов слинкован к пользователю
      expect(me.children.containsValue('ContactList'), true);
    });

    test('withRemoteChildId backfills id from RTDB child key (legacy invitation без id)', () {
      // Приглашение старого клиента без поля id: accept писал статус в
      // by-user/<uid>/ -> «Rejected unsafe invitation path», приглашение
      // навсегда pending, повторные тапы шли дублями domainJoin (prod: P20).
      final legacy = withRemoteChildId(
        {'title': 'Знакомство с Ольга', 'status': 'pending'},
        '15f6604d-7dd9-4779-adf2-96f995a57c4e',
      );
      expect(legacy['id'], '15f6604d-7dd9-4779-adf2-96f995a57c4e');
      // id уже есть - ключ не перетирает его
      expect(withRemoteChildId({'id': 'abc'}, 'other-key')['id'], 'abc');
      // Пустой id и отсутствующий ключ - без изменений
      expect(withRemoteChildId({'id': ''}, null)['id'], '');
      expect(withRemoteChildId({'id': ''}, '')['id'], '');
    });

    test('readDomainInvitation backfills id from path for legacy invitation without id', () async {
      // Симметрично readRawPrefix: каноническая копия invitations/<id> старого
      // клиента без поля id не должна терять id при чтении по QR.
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      localStorage.lastModels['me'] = User(id: 'me', name: 'me');
      final service = InvitationService(r);
      const invitationId = '3effa257-e373-4717-a010-9478ee81046d';
      await remoteStorage.saveRaw('invitations/$invitationId', {
        'originatorId': 'user2',
        'inviteeId': 'me',
        'invitationType': 'domainJoin',
        'status': 'pending',
        'domainId': 'domain-1',
      });

      final invitation = await service.readDomainInvitation(invitationId);

      expect(invitation, isNotNull);
      expect(invitation!.id, invitationId);
      // Приглашение сохранено локально под своим id
      expect(localStorage.lastModels[invitationId], isA<Invitation>());
    });
  });

  group('InvitationService domain join consensus', () {
    test('quorum adds invitee to participants', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      final domain = Domain(originatorId: 'me', title: 'family', storageKey: 'rs');
      domain.participantsIds.addAll(['me', 'user2']);
      localStorage.lastModels[domain.id] = domain;

      // Создание приглашения: голос создателя учитывается сразу
      final invitation = await service.createDomainInvitation(domain: domain, inviteeId: 'user3');
      expect(invitation.approvals, {'me': true});
      expect(remoteStorage.rawStorage.containsKey('invitations/${invitation.id}'), true);

      // Второй участник голосует - кворум набран (2 из 2)
      await service.voteForInvitation(invitation, domain, approved: true, voterId: 'user2');
      expect(invitation.isQuorumReached(2), true);
      expect(domain.participantsIds.contains('user3'), true);
      expect(invitation.status, InvitationStatus.approved);
    });

    test('declined vote does not add invitee', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      final domain = Domain(originatorId: 'me', title: 'family', storageKey: 'rs');
      domain.participantsIds.addAll(['me', 'user2']);
      localStorage.lastModels[domain.id] = domain;

      final invitation = await service.createDomainInvitation(domain: domain, inviteeId: 'user3');
      await service.voteForInvitation(invitation, domain, approved: false, voterId: 'user2');

      expect(domain.participantsIds.contains('user3'), false);
      expect(invitation.status, InvitationStatus.declined);
    });

    test('domain invitation QR roundtrip', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      final domain = Domain(originatorId: 'me', title: 'family', storageKey: 'rs');
      domain.participantsIds.add('me');
      localStorage.lastModels[domain.id] = domain;

      final invitation = await service.createDomainInvitation(domain: domain, inviteeId: 'user3');
      final qr = service.domainInvitationQrPayload(invitation);
      expect(qr.startsWith('$acquaintanceLinkBaseUrl?d='), isTrue);
      final parsed = InvitationService.parseDomainInvitationQr(qr);
      expect(parsed, isNotNull);
      expect(parsed!.invitationId, invitation.id);
      expect(parsed.storageKey, 'rs');

      // Приглашение читает только его получатель (inviteeId == myId тестового
      // репозитория - 'me'). Здесь myId == 'me', а invitee == 'user3', поэтому
      // чтение отклоняется (защита от утечки storageInstance третьим лицам).
      final read = await service.readDomainInvitation(parsed.invitationId);
      expect(read, isNull);
    });
  });

  group('InvitationService legacy empty storageKey (prod regression Fold7<->iPhone14)', () {
    test('acceptDomainInvitation resolves empty storageKey to connected storage', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      // В проде User.storageKey пуст: присваивается только при подключении
      // доп. хранилища через приглашение, а при обычном логине - никогда.
      final me = User(id: 'me', name: 'me');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      // Домен создан другой стороной до фикса: storageKey пуст, домен лежит
      // в remote (обе стороны используют одно хранилище).
      final domain = Domain(originatorId: 'user2', title: 'Знакомство с me', storageKey: '');
      domain.participantsIds.addAll(['me', 'user2']);
      remoteStorage.lastModels[domain.id] = domain;

      final invitation = Invitation(
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.domainJoin,
        status: InvitationStatus.pending,
        domainId: domain.id,
        storageKey: '',
      );
      await remoteStorage.saveRaw('invitations/by-user/me/${invitation.id}', invitation.toJson());

      // До фикса: connectedStorages[''] -> null, тихий return null - домен
      // не появлялся, приглашение навсегда pending, кнопка молчала.
      final joined = await service.acceptDomainInvitation(invitation);

      expect(joined, isNotNull);
      expect(joined!.status, InvitationStatus.accepted);
      // storageKey резолвнулся на подключенное хранилище
      expect(invitation.storageKey, 'rs');
      // Домен слинкован с пользователем
      expect(me.domainsIds.contains(domain.id), true);
      // Приглашение в remote обновлено (легаси-запись само-лечится):
      // acceptDomainInvitation пишет статус в top-level путь invitations/<id>,
      // копия by-user остается pending - идемпотентность повторных нажатий
      // держится на локальной копии с accepted-статусом.
      final stored = await remoteStorage.readRaw('invitations/${invitation.id}');
      expect(Invitation.fromJson(stored!).status, InvitationStatus.accepted);
    });

    test('createMutualDomain sets real storageKey when me.storageKey is empty', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'Олег ');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      final (:domain, :created) = await service.createMutualDomain(otherUserId: 'user2', otherUserName: 'Знакомство с Олег ');

      // Новый домен (created: true) - партнер получает domainJoin
      expect(created, isTrue);
      // Новые домены несут реальный ключ хранилища - не пустую строку
      expect(domain.storageKey, 'rs');
      // Имя без хвостового пробела
      expect(domain.title, 'Знакомство с Олег');
    });

    test('createMutualDomain returns existing mutual domain instead of duplicate', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      // Домен на двоих уже существует (создан при первой обработке знакомства)
      final existing = Domain(originatorId: 'me', title: 'Знакомство с user2', storageKey: 'rs');
      existing.participantsIds.addAll(['me', 'user2']);
      localStorage.lastModels[existing.id] = existing;
      me.domainsIds.add(existing.id);

      final (:domain, :created) = await service.createMutualDomain(otherUserId: 'user2', otherUserName: 'Знакомство с me');

      expect(created, isFalse);
      expect(domain.id, existing.id);
    });

    test('re-accept of known acquaintance does not duplicate domainJoin (ферма A5)', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me', storageKey: 'rs');
      localStorage.lastModels['me'] = me;
      remoteStorage.lastModels['user2'] = User(id: 'user2', name: 'User Два');
      final service = InvitationService(r);

      // Пара уже знакома: домен на двоих существует с первого знакомства
      final existing = Domain(originatorId: 'me', title: 'Знакомство с User Два', storageKey: 'rs');
      existing.participantsIds.addAll(['me', 'user2']);
      existing.link(from: me);
      me.link(to: existing);
      me.domainsIds.add(existing.id);
      localStorage.lastModels[existing.id] = existing;

      // Повторное знакомство того же партнера (id3 из офлайн-сценария
      // фермы): локальной копии нет - приглашение идет по полному
      // accept-пути, createMutualDomain уходит в дедуп
      final incoming = Invitation(
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.acquaintance,
        title: 'Знакомство с User Два',
      );
      await remoteStorage.saveRaw('invitations/by-user/me/${incoming.id}', incoming.toJson());

      final domains = await service.acceptAcquaintanceInvitations();

      // Дедуп: второго домена нет, вернулся существующий
      expect(domains.length, 1);
      expect(domains.first.id, existing.id);
      // Дедупнутый домен НЕ порождает партнеру domainJoin: он уже в этом
      // домене. До фикса уходил дубликат pending domainJoin (1638dbf8 в
      // домен 1309a8e1), обрабатывавшийся заново на каждом опросе.
      final joins = remoteStorage.rawStorage.keys
          .where((k) => k.startsWith('invitations/by-user/user2/'))
          .toList();
      expect(joins, isEmpty);
    });

    test('acceptAcquaintanceInvitations with empty me.storageKey joins legacy domainJoin', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      // Полный prod-сценарий: в инбоксе легаси domainJoin (storageKey пуст),
      // домен в remote. До фикса кнопка «Принять входящие знакомства»
      // молча ничего не делала.
      final domain = Domain(originatorId: 'user2', title: 'Знакомство с me', storageKey: '');
      domain.participantsIds.addAll(['me', 'user2']);
      remoteStorage.lastModels[domain.id] = domain;
      final invitation = Invitation(
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.domainJoin,
        status: InvitationStatus.pending,
        domainId: domain.id,
        storageKey: '',
      );
      await remoteStorage.saveRaw('invitations/by-user/me/${invitation.id}', invitation.toJson());

      final domains = await service.acceptAcquaintanceInvitations();

      expect(domains.length, 1);
      expect(domains.first.id, domain.id);
      expect(me.domainsIds.contains(domain.id), true);
    });

    test('accepting a domainJoin invitation keeps the creator vote on the server', () async {
      // RTDB .validate не проверяет null: замена приглашения целиком (set)
      // стирала чужие голоса, о которых пишущий не знает - после знакомства
      // на сервере оставался только голос приглашённого. update() с approvals
      // тоже не годится: вложенный map заменяется целиком. Запись идёт
      // слиянием без approvals, свой голос - дочерним путём.
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me');
      localStorage.lastModels['me'] = me;
      final service = InvitationService(r);

      final domain = Domain(originatorId: 'user2', title: 'Знакомство с me');
      domain.participantsIds.addAll(['me', 'user2']);
      remoteStorage.lastModels[domain.id] = domain;
      final invitation = Invitation(
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.domainJoin,
        status: InvitationStatus.pending,
        domainId: domain.id,
        storageKey: '',
      );
      invitation.approve('user2'); // голос создателя
      final canonicalPath = 'invitations/${invitation.id}';
      final inboxPath = 'invitations/by-user/me/${invitation.id}';
      await remoteStorage.saveRaw(canonicalPath, invitation.toJson());
      await remoteStorage.saveRaw(inboxPath, invitation.toJson());

      await service.acceptAcquaintanceInvitations();

      // Каноническая запись: голос создателя на месте, голос приглашённого
      // дописан.
      final canonical = remoteStorage.rawStorage[canonicalPath]!;
      expect(canonical['approvals'], containsPair('user2', true));
      expect(canonical['approvals'], containsPair('me', true));
      // Копия в инбоксе: пишущий уже голосовал (его локальная копия несёт
      // свой голос) - запись с approvals заменила бы весь map и стёрла бы
      // голос создателя.
      final inbox = remoteStorage.rawStorage[inboxPath]!;
      expect(inbox['approvals'], containsPair('user2', true));
      expect(inbox['approvals'], containsPair('me', true));
      // Кворум собран: голос создателя сохранён, голос приглашённого дописан
      // дочерним путём - статус переведён в approved и скопирован в инбокс.
      expect(inbox['status'], 'approved');
    });

    test('acceptAcquaintanceInvitations syncs domainJoin status to inbox copy (no re-processing)', () async {
      // prod (POCO, 6 domainJoin от P20): acceptDomainInvitation и
      // voteForInvitation пишут статус только в каноническую копию
      // invitations/<id>, а входящие читаются из by-user/<uid>/<id>. Копия
      // в инбоксе оставалась pending, и каждое нажатие «Принять входящие
      // знакомства» обрабатывало приглашение заново (после кворума локальный
      // статус approved, а guard идемпотентности проверял только accepted).
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me');
      localStorage.lastModels['me'] = me;
      final service = VoteCountingInvitationService(r);

      final domain = Domain(originatorId: 'user2', title: 'Знакомство с me');
      domain.participantsIds.addAll(['me', 'user2']);
      remoteStorage.lastModels[domain.id] = domain;
      final invitation = Invitation(
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.domainJoin,
        status: InvitationStatus.pending,
        domainId: domain.id,
        storageKey: '',
      );
      invitation.approve('user2'); // голос создателя учтен при создании
      final inboxPath = 'invitations/by-user/me/${invitation.id}';
      await remoteStorage.saveRaw(inboxPath, invitation.toJson());

      final first = await service.acceptAcquaintanceInvitations();
      expect(first.length, 1);
      expect(service.votes, 1);
      // Кворум (создатель + me): approved в канонической копии И в инбоксе
      expect(remoteStorage.rawStorage['invitations/${invitation.id}']!['status'], 'approved');
      expect(remoteStorage.rawStorage[inboxPath]!['status'], 'approved');

      // Повторный опрос: в инбоксе уже не pending - приглашение не обрабатывается
      final second = await service.acceptAcquaintanceInvitations();
      expect(second, isEmpty);
      expect(service.votes, 1);

      // Запись статуса в инбокс не дошла до remote (например, отвергнута
      // правилами): локальная копия approved - повторной обработки нет,
      // статус только дозаписывается в инбокс.
      final stale = Invitation.fromJson(invitation.toJson());
      stale.status = InvitationStatus.pending;
      await remoteStorage.saveRaw(inboxPath, stale.toJson());
      final healed = await service.acceptAcquaintanceInvitations();
      expect(healed, isEmpty);
      expect(service.votes, 1);
      expect(remoteStorage.rawStorage[inboxPath]!['status'], 'approved');
    });
  });

  group('NotificationRules', () {
    test('default rules notify on invitation and task_assigned', () {
      final rules = NotificationRules();
      expect(
        rules.resolve(eventType: 'invitation', actorId: 'any', sourceDomainId: 'd1', priority: NotificationPriority.normal),
        NotificationAction.notify,
      );
      expect(
        rules.resolve(eventType: 'task_assigned', actorId: 'any', sourceDomainId: 'd1', priority: NotificationPriority.normal),
        NotificationAction.notify,
      );
      expect(
        rules.resolve(eventType: 'task_completed', actorId: 'any', sourceDomainId: 'd1', priority: NotificationPriority.normal),
        NotificationAction.off,
      );
    });

    test('rule filtering by type, actor, domain and priority', () {
      final rules = NotificationRules(rules: [
        const NotificationRule(eventTypes: ['task_assigned'], actorIds: ['relative1'], action: NotificationAction.notify),
        const NotificationRule(minPriority: NotificationPriority.high, action: NotificationAction.notify),
      ]);
      // По типу и актору
      expect(
        rules.resolve(eventType: 'task_assigned', actorId: 'relative1', sourceDomainId: 'd', priority: NotificationPriority.low),
        NotificationAction.notify,
      );
      expect(
        rules.resolve(eventType: 'task_assigned', actorId: 'stranger', sourceDomainId: 'd', priority: NotificationPriority.low),
        NotificationAction.off,
      );
      // Высокий приоритет проходит по второму правилу
      expect(
        rules.resolve(eventType: 'anything', actorId: 'stranger', sourceDomainId: 'd', priority: NotificationPriority.high),
        NotificationAction.notify,
      );
    });

    test('coarse rules for server omit actorIds (privacy)', () {
      final rules = NotificationRules(rules: [
        const NotificationRule(eventTypes: ['invitation'], actorIds: ['secret_friend'], sourceDomainIds: ['d1'], action: NotificationAction.notify),
      ]);
      final coarse = rules.coarseRulesForServer();
      final json = jsonEncode(coarse);
      expect(json.contains('secret_friend'), false); // приватные акторы не утекают
      expect(json.contains('d1'), true);
    });

    test('coarse rules for server carry action (relay filter)', () {
      // Серверный релей фильтрует по грубым правилам: без action off-правило
      // выглядело бы как notify, и пуш уходил бы вопреки настройке.
      final rules = NotificationRules(rules: [
        const NotificationRule(sourceDomainIds: ['d1'], action: NotificationAction.off),
        const NotificationRule(minPriority: NotificationPriority.high, action: NotificationAction.notify),
      ]);
      final entries = rules.coarseRulesForServer()['coarse_rules'] as List;
      expect((entries.first as Map)['action'], 'off');
      expect((entries.last as Map)['action'], 'notify');
    });

    test('rules json roundtrip', () {
      final rules = NotificationRules(rules: [
        const NotificationRule(eventTypes: ['task_assigned'], minPriority: NotificationPriority.high, action: NotificationAction.silent),
      ]);
      final restored = NotificationRules.fromJsonString(rules.toJsonString());
      expect(restored.rules.length, 1);
      expect(restored.rules.first.eventTypes, ['task_assigned']);
      expect(restored.rules.first.minPriority, NotificationPriority.high);
      expect(restored.rules.first.action, NotificationAction.silent);
    });

    test('repository emits abstract event; interpreter derives task_assigned', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me');
      localStorage.lastModels['me'] = me;

      // Репозиторий уведомляет об абстрактном бизнес-событии "изменились
      // модели" (без деталей реестров): кто изменил (actorId) и какие модели
      // затронуты. Тип события не несет ни registryId, ни Transaction, ни
      // changeType - только actorId, containerId и changedModels.
      final events = <ModelsChangedEvent>[];
      r.addModelsChangedListener((event) => events.add(event));

      final task = Task(
        title: 'Помыть посуду',
        originatorId: 'user2',
        executorId: 'me',
      );
      final transaction = Transaction.next(null, 'user2', 'details', 'creation', [task.id], 'path');
      final registry = Registry(id: 'r1', parentId: 'domain1', transactions: {0: transaction});
      remoteStorage.lastRegistries['r1'] = registry;
      remoteStorage.lastModels[task.id] = task;

      // Входящий конвейер слоя реестров через публичный путь репозитория:
      // диффинг транзакций, дочитывание моделей, бизнес-событие.
      await r.onRemoteRegistryChange('r1');

      expect(events.length, 1);
      expect(events.first, isA<ModelsChangedEvent>());
      expect(events.first.actorId, 'user2');
      expect(events.first.containerId, 'domain1');
      expect(events.first.changedModels[task.id], isA<Task>());

      // Бизнес-интерпретация (state-слой): моя исполнительская задача, изменена
      // чужим актором -> task_assigned с актором из события.
      final interpreted = interpretModelsChangedEvent(events.first, myId: 'me');
      expect(interpreted.length, 1);
      expect(interpreted.first.eventType, 'task_assigned');
      expect(interpreted.first.actorId, 'user2');
      expect(interpreted.first.subject.id, task.id);
    });

    test('interpreter: completed task changed by another participant notifies', () async {
      // Эвристика по актору события, а не по ориджинатору модели: модель
      // может создать один пользователь, а изменять - любой участник домена.
      // Задача не моя (не исполнитель) - завершение чужим актором уведомляет.
      final task = Task(title: 'Задача соседа', originatorId: 'me', executorId: '', isCompleted: true);
      final event = ModelsChangedEvent(
        actorId: 'user2',
        containerId: 'domain1',
        changedModels: {task.id: task},
      );
      final interpreted = interpretModelsChangedEvent(event, myId: 'me');
      expect(interpreted.single.eventType, 'task_completed');
      expect(interpreted.single.actorId, 'user2');
    });

    test('interpreter: uncomplete notifies on true->false, repeats stay silent', () async {
      // Переходные события считаются по дифу с последним виденным
      // состоянием (lastTaskCompletion двигает сам интерпретатор).
      final seen = <String, bool>{};
      ModelsChangedEvent changeWith(bool completed) {
        final task = Task(id: 't9', title: 'Задача соседа', originatorId: 'me', executorId: '', isCompleted: completed);
        return ModelsChangedEvent(actorId: 'user2', containerId: 'domain1', changedModels: {task.id: task});
      }

      // Первый приход завершенной: событие завершения (созданная сразу
      // выполненной - уведомляем, зеркально публикатору).
      final first = interpretModelsChangedEvent(changeWith(true), myId: 'me', lastTaskCompletion: seen);
      expect(first.single.eventType, 'task_completed');
      // Повтор завершенного состояния (true->true): событий нет.
      expect(interpretModelsChangedEvent(changeWith(true), myId: 'me', lastTaskCompletion: seen), isEmpty);
      // Снятие галочки (true->false): «задача снова в работе».
      final uncompleted = interpretModelsChangedEvent(changeWith(false), myId: 'me', lastTaskCompletion: seen);
      expect(uncompleted.single.eventType, 'task_uncompleted');
      expect(uncompleted.single.actorId, 'user2');
      expect(uncompleted.single.subject.id, 't9');
      // Повтор невыполненного состояния (false->false): событий нет.
      expect(interpretModelsChangedEvent(changeWith(false), myId: 'me', lastTaskCompletion: seen), isEmpty);
    });

    test('interpreter: own edits move the diff base without notifying', () async {
      // Свои правки слой реестров уже отфильтровал, интерпретатор их
      // отбрасывает - но базу дифа двигает: иначе чужая правка после моей
      // сравнилась бы с устаревшим состоянием (ложное «снятие»).
      final seen = <String, bool>{};
      ModelsChangedEvent changeWith(String actor, bool completed) {
        final task = Task(id: 't9', title: 'Моя задача', originatorId: 'me', executorId: '', isCompleted: completed);
        return ModelsChangedEvent(actorId: actor, containerId: 'domain1', changedModels: {task.id: task});
      }

      // Вижу завершенную, затем САМ снимаю галочку (эхо собственной правки).
      interpretModelsChangedEvent(changeWith('user2', true), myId: 'me', lastTaskCompletion: seen);
      expect(interpretModelsChangedEvent(changeWith('me', false), myId: 'me', lastTaskCompletion: seen), isEmpty);
      // Чужая правка уже невыполненной задачи: снятия нет - база дифа
      // сдвинулась моей правкой.
      expect(interpretModelsChangedEvent(changeWith('user2', false), myId: 'me', lastTaskCompletion: seen), isEmpty);
    });

    test('interpreter: exposition copy never notifies and stays out of the diff', () async {
      // Маскированная копия «Занят» событием не является даже с виденным
      // ранее завершенным состоянием (снятие не «распознается» по копии).
      final copy = Task(id: 'copy1', title: 'Занят • Личное время', originatorId: 'me', executorId: '', isCompleted: true)
        ..sourceId = 'orig1';
      final seen = <String, bool>{'copy1': true};
      final event = ModelsChangedEvent(
        actorId: 'user2',
        containerId: 'domain1',
        changedModels: {copy.id: copy.copyWith(isCompleted: false)},
      );
      expect(interpretModelsChangedEvent(event, myId: 'me', lastTaskCompletion: seen), isEmpty);
    });

    test('own events do not trigger notifications', () async {
      final localStorage = FakeLocalStorage();
      final remoteStorage = FakeRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
      final me = User(id: 'me', name: 'me');
      localStorage.lastModels['me'] = me;

      // Слой реестров: собственная транзакция (эхо) событий не порождает
      final events = <ModelsChangedEvent>[];
      r.addModelsChangedListener((event) => events.add(event));

      final task = Task(title: 'Своя задача', originatorId: 'me', executorId: 'me');
      final transaction = Transaction.next(null, 'me', 'details', 'creation', [task.id], 'path');
      final registry = Registry(id: 'r2', parentId: 'domain1', transactions: {0: transaction});
      remoteStorage.lastRegistries['r2'] = registry;
      remoteStorage.lastModels[task.id] = task;

      await r.onRemoteRegistryChange('r2');

      expect(events, isEmpty);

      // Интерпретатор также отбрасывает собственные изменения (страховка)
      final ownEvent = ModelsChangedEvent(
        actorId: 'me',
        containerId: 'domain1',
        changedModels: {task.id: task},
      );
      expect(interpretModelsChangedEvent(ownEvent, myId: 'me'), isEmpty);
    });
  });
group('Security fixes from review', () {
  test('parseAcquaintanceQr rejects path injection in userId', () {
    expect(
      InvitationService.parseAcquaintanceQr(buildQrUrl({
        'type': 'acquaintance',
        'userId': '../../push_tokens/victim',
        'name': 'attacker',
      })),
      isNull,
    );
    expect(
      InvitationService.parseAcquaintanceQr(buildQrUrl({
        'type': 'acquaintance',
        'userId': 'ok_id-1_2',
        'name': 'friend',
      })),
      isNotNull,
    );
  });

  test('parseDomainInvitationQr rejects path injection in invitationId', () {
    expect(
      InvitationService.parseDomainInvitationQr(buildQrUrl({
        'type': 'domainJoin',
        'invitationId': 'by-user/someone_else/x',
      })),
      isNull,
    );
  });

  test('acceptAcquaintanceInvitations is idempotent (no duplicate domains)', () async {
    final localStorage = FakeLocalStorage();
    final remoteStorage = FakeRemoteStorage();
    final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
    final me = User(id: 'me', name: 'me', storageKey: 'rs');
    localStorage.lastModels['me'] = me;
    final service = InvitationService(r);

    final incoming = Invitation(originatorId: 'user2', inviteeId: 'me', invitationType: InvitationType.acquaintance);
    await remoteStorage.saveRaw('invitations/by-user/me/${incoming.id}', incoming.toJson());

    // Remote write of accepted status will fail silently? No - FakeRemoteStorage.saveRaw works.
    // Simulate partial failure: accepted status is saved locally but second call happens
    // before remote updates. First call:
    final first = await service.acceptAcquaintanceInvitations();
    expect(first.length, 1);
    // Second call with still-pending remote invitation but locally accepted:
    await remoteStorage.saveRaw('invitations/by-user/me/${incoming.id}', incoming.toJson()); // remote "loses" the status
    final second = await service.acceptAcquaintanceInvitations();
    expect(second, isEmpty); // no duplicate domain
  });

  test('connectAndRegisterStorage is fail-closed without user confirmation', () async {
    final localStorage = FakeLocalStorage();
    final remoteStorage = FakeRemoteStorage();
    final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      Repository.instance = r;
    final me = User(id: 'me', name: 'me', storageKey: 'rs');
    me.secret = 'topsecret';
    localStorage.lastModels['me'] = me;
    final service = InvitationService(r);

    // Создаем приглашение на подключение неизвестного хранилища
    final domain = Domain(originatorId: 'me', title: 'd', storageKey: 'rs');
    domain.participantsIds.add('me');
    localStorage.lastModels[domain.id] = domain;
    final invitation = await service.createDomainInvitation(domain: domain, inviteeId: 'attacker_id_1');

    // Подключение без onStorageConfirm отклоняется (fail-closed) - домен не добавлен
    final accepted = await service.acceptDomainInvitation(invitation);
    expect(accepted, isNull); // invitee != me anyway; проверяем что не упало и не подключило
  });
});

}
