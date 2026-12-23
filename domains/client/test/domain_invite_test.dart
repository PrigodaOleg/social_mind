import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/invitation/invitation.dart';

/// Шаг 30 - приглашение в существующий домен: приглашение контакта
/// (каноническая запись + индекс by-domain + выдача при кворуме), голос
/// участников, отзыв, присоединение приглашаемого по approved.
///
/// Фейки - упрощенные версии из collaboration_test.dart; readRawPrefix
/// подставляет id из ключа узла, как реальный FirebaseStorage
/// (withRemoteChildId), saveRawChild с null удаляет узел (set(null) в RTDB).
class FakeLocalStorage extends LocalStorage {
  FakeLocalStorage([this.userId = 'me']);
  final String userId;
  Map<String, Model> lastModels = {};
  Map<String, Model> oldModels = {};
  Map<String, Registry> lastRegistries = {};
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
        lastRegistries[item.id!] = item;
      }
    }
    return items.length;
  }

  @override
  String? getUserId() => userId;

  @override
  dynamic getItem({required String id}) {
    if (id == userId) return lastModels[userId] ?? User(id: userId, name: userId);
    return lastModels[id];
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return lastRegistries[id];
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

  @override
  Future<void> deleteItem(String id) async {
    lastModels.remove(id);
  }
}

class FakeRemoteStorage extends RemoteStorage {
  Map<String, Model> lastModels = {};
  Map<String, Map<String, dynamic>> rawStorage = {};

  // Для bloc-тестов: готовое хранилище (canReadIncoming/saveRaw-гейты).
  bool ready = true;
  @override
  bool get isReady => ready;

  @override
  Future<int> saveItems(Map<String, dynamic> items,
      {Map<String, Map<String, Set<String>>> deletions = const {}}) async {
    for (final item in items.values) {
      if (item is Model) lastModels[item.id] = models[item.type]!(item.toJson());
    }
    return items.length;
  }

  @override
  Future<Map<String, Registry>> readRegistries(
      {List<String>? ids, List<(String id, int? count)>? idsCounts, int count = 1}) async {
    return {};
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    return Map.fromEntries(lastModels.entries
        .where((e) => ids.contains(e.key))
        .map((e) => MapEntry(e.key, models[e.value.type]!(e.value.toJson()))));
  }

  @override
  Future<dynamic> getItem({required String id}) async => lastModels[id];

  @override
  Future<bool> saveRaw(String path, Map<String, dynamic> json, {bool merge = false}) async {
    // Контракт транспорта: не готово - запись не подтверждена
    if (!ready) return false;
    rawStorage[path] = merge ? {...?rawStorage[path], ...json} : json;
    return true;
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    if (!ready) return false;
    // null - удаление узла (set(null) в RTDB): убираем точную запись,
    // а для промежуточного пути - ключ внутри существующего объекта.
    if (value == null) {
      if (rawStorage.containsKey(path)) {
        rawStorage.remove(path);
        return true;
      }
      final segments = path.split('/');
      for (final entry in rawStorage.entries) {
        if (entry.key.startsWith('$path/')) rawStorage.remove(entry.key);
      }
      final parent = rawStorage[segments.sublist(0, segments.length - 1).join('/')];
      if (parent != null) {
        parent[segments.last] = null;
        return true;
      }
      return false;
    }
    // Примитив - в ближайший существующий объект по пути (как в RTDB).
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
    return rawStorage.entries
        .where((e) => e.key.startsWith(pathPrefix))
        .map((e) => {...e.value, 'id': e.key.split('/').last})
        .toList();
  }
}

Repository _repoFor(FakeLocalStorage ls, FakeRemoteStorage rs) {
  final r = Repository(localStorage: ls, remoteStorages: {'rs': rs});
  Repository.instance = r;
  return r;
}

/// Голос партнёра p2: закрывает кворум пары и доставляет приглашение
/// приглашаемому. Возвращает id приглашения.
Future<String> _approveAsPartner(
  FakeLocalStorage authorLs,
  FakeRemoteStorage rs,
  Domain domain,
) async {
  final ls2 = FakeLocalStorage('p2');
  Repository.instance = _repoFor(ls2, rs);
  ls2.lastModels['p2'] = User(id: 'p2', name: 'Петя', storageKey: 'rs');
  final domain2 = Domain.fromJson((authorLs.lastModels[domain.id] as Domain).toJson());
  ls2.lastModels[domain.id] = domain2;
  final service = InvitationService(Repository.instance);
  final proposals = await service.readDomainProposals(domain.id);
  expect(proposals, isNotEmpty);
  final voted = await service.voteOnDomainProposal(proposals.first, domain2);
  expect(voted, isTrue);
  return proposals.first.invitation.id;
}

Invitation _canonical(FakeRemoteStorage rs, String id) =>
    Invitation.fromJson(rs.rawStorage['invitations/$id']!);

void main() {
  test('inviteToDomain: домен на одного - approved сразу, индекс и инбокс записаны', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    final r = _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    ls.lastModels[domain.id] = domain;
    final service = InvitationService(r);

    final result = await service.inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u2', name: 'Маша'),
    );

    expect(result.sent, isTrue);
    // Кворум из одного участника (голос создателя) - сразу approved
    expect(result.invitation.status, InvitationStatus.approved);
    // Само-регистрация создателя: домен без участников получил его в participantsIds
    expect((ls.lastModels[domain.id] as Domain).participantsIds, ['me']);
    // Новая форма записи: имена - снимками, без литеральных префиксов
    final canonical = rs.rawStorage['invitations/${result.invitation.id}']!;
    expect(canonical['title'], 'Семья');
    expect(canonical['description'], 'Олег');
    expect(canonical['inviteeName'], 'Маша');
    expect(canonical['status'], 'approved');
    // Индекс для голосующих
    expect(
      rs.rawStorage['invitations/by-domain/${domain.id}/${result.invitation.id}'],
      {'originatorId': 'me'},
    );
    // Выдача: копия в инбоксе приглашаемого уже approved
    final copy = rs.rawStorage['invitations/by-user/u2/${result.invitation.id}']!;
    expect(copy['status'], 'approved');
  });

  test('inviteToDomain: домен на двоих - pending, выдачи без голоса партнёра нет', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    final r = _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    final service = InvitationService(r);

    final result = await service.inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );

    expect(result.sent, isTrue);
    expect(result.invitation.status, InvitationStatus.pending);
    expect(
      rs.rawStorage['invitations/by-user/u3/${result.invitation.id}'],
      isNull,
    );
    expect(
      rs.rawStorage['invitations/by-domain/${domain.id}/${result.invitation.id}'],
      isNotNull,
    );
  });

  test('inviteToDomain: дубль на пару (домен, приглашаемый) не создаётся', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    final r = _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    ls.lastModels[domain.id] = domain;
    final service = InvitationService(r);
    final contact = Contact(userId: 'u2', name: 'Маша');

    final first = await service.inviteToDomain(domain: domain, contact: contact);
    final second = await service.inviteToDomain(domain: domain, contact: contact);

    expect(second.invitation.id, first.invitation.id);
    final canonicals = rs.rawStorage.keys
        .where((k) =>
            k.startsWith('invitations/') &&
            !k.startsWith('invitations/by-') &&
            RegExp(r'^invitations/[^/]+$').hasMatch(k))
        .toList();
    expect(canonicals.length, 1);
  });

  test('inviteToDomain: не моё участие - отказ (приглашает участник домена)', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    final r = _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'p2', title: 'Чужой', storageKey: 'rs');
    domain.participantsIds.addAll(['p2', 'p3']);
    ls.lastModels[domain.id] = domain;
    final service = InvitationService(r);

    expect(
      () => service.inviteToDomain(
        domain: domain,
        contact: Contact(userId: 'u9', name: 'X'),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('voteOnDomainProposal: закрывший кворум доставляет приглашение приглашаемому', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    final authorService = InvitationService(Repository.instance);

    await authorService.inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );

    // Вторая сторона: тот же fake remote, свой локальный пользователь
    final ls2 = FakeLocalStorage('p2');
    Repository.instance = _repoFor(ls2, rs);
    ls2.lastModels['p2'] = User(id: 'p2', name: 'Петя', storageKey: 'rs');
    final domain2 = Domain.fromJson((ls.lastModels[domain.id] as Domain).toJson());
    ls2.lastModels[domain.id] = domain2;
    final p2Service = InvitationService(Repository.instance);

    final proposals = await p2Service.readDomainProposals(domain.id);
    expect(proposals.length, 1);
    expect(proposals.first.votedByMe, isFalse);
    expect(proposals.first.authoredByMe, isFalse);

    final voted = await p2Service.voteOnDomainProposal(proposals.first, domain2);
    expect(voted, isTrue);

    final id = proposals.first.invitation.id;
    // Голос под своим ключом в канонической записи
    expect(_canonical(rs, id).approvals['p2'], isTrue);
    // Кворум пары - голос партнёра: статус approved
    expect(_canonical(rs, id).status, InvitationStatus.approved);
    // Выдача закрывшим кворум: копия в инбоксе приглашаемого - approved
    final copy = rs.rawStorage['invitations/by-user/u3/$id'];
    expect(copy?['status'], 'approved');
    // Приглашаемый НЕ внесён в participantsIds: он подключится сам
    expect(domain2.participantsIds.contains('u3'), isFalse);
  });

  test('voteOnDomainProposal: «не согласен» отменяет предложение, выдачи нет', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    await InvitationService(Repository.instance).inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );

    final ls2 = FakeLocalStorage('p2');
    Repository.instance = _repoFor(ls2, rs);
    ls2.lastModels['p2'] = User(id: 'p2', name: 'Петя', storageKey: 'rs');
    final domain2 = Domain.fromJson((ls.lastModels[domain.id] as Domain).toJson());
    ls2.lastModels[domain.id] = domain2;
    final p2Service = InvitationService(Repository.instance);
    final proposals = await p2Service.readDomainProposals(domain.id);
    final id = proposals.first.invitation.id;

    final voted = await p2Service.voteOnDomainProposal(proposals.first, domain2, approved: false);

    expect(voted, isTrue);
    // declined зарезервирован за приглашаемым: отказ группы - canceled
    expect(_canonical(rs, id).status, InvitationStatus.canceled);
    expect(rs.rawStorage['invitations/by-user/u3/$id'], isNull);
  });

  test('withdrawDomainProposal: автор отзывает pending; повтор - no-op', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    final service = InvitationService(Repository.instance);
    final sent = await service.inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );

    expect(await service.withdrawDomainProposal(sent.invitation), isTrue);
    expect(_canonical(rs, sent.invitation.id).status, InvitationStatus.canceled);
    // Повторный отзыв не-pending - false
    expect(await service.withdrawDomainProposal(sent.invitation), isFalse);
  });

  test('acceptIncomingInvitation: approved - присоединение, self в participantsIds, контакт на пригласившего', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    await InvitationService(Repository.instance).inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );
    // Голос партнёра закрывает кворум (см. тест выше) - переиспользуем исход:
    final ls2 = FakeLocalStorage('p2');
    Repository.instance = _repoFor(ls2, rs);
    ls2.lastModels['p2'] = User(id: 'p2', name: 'Петя', storageKey: 'rs');
    final domain2 = Domain.fromJson((ls.lastModels[domain.id] as Domain).toJson());
    ls2.lastModels[domain.id] = domain2;
    final proposals = await InvitationService(Repository.instance).readDomainProposals(domain.id);
    await InvitationService(Repository.instance).voteOnDomainProposal(proposals.first, domain2);
    final invitationId = proposals.first.invitation.id;

    // Домен лежит в remote - приглашаемый читает его при присоединении
    rs.lastModels[domain.id] = Domain.fromJson(domain2.toJson());

    // Третья сторона: приглашаемый
    final ls3 = FakeLocalStorage('u3');
    Repository.instance = _repoFor(ls3, rs);
    final me3 = User(id: 'u3', name: 'Маша', storageKey: 'rs');
    ls3.lastModels['u3'] = me3;
    final u3Service = InvitationService(Repository.instance);

    final joined = await u3Service.acceptIncomingInvitation(invitationId);

    expect(joined, isNotNull);
    // Приглашаемый внесён себя в participantsIds (одна пачка - локально)
    expect((ls3.lastModels[domain.id] as Domain).participantsIds, contains('u3'));
    // Домен в моих доменах
    expect(me3.domainsIds.contains(domain.id), isTrue);
    // Каноническая запись - accepted
    expect(_canonical(rs, invitationId).status, InvitationStatus.accepted);
    // Копия инбокса - accepted (без повторной обработки на следующем опросе)
    final copy = rs.rawStorage['invitations/by-user/u3/$invitationId']!;
    expect(copy['status'], 'accepted');
    // Контакт на пригласившего создан (решение 23.12.2026)
    final lists = ls3.lastModels.values.whereType<ContactList>().toList();
    expect(lists, isNotEmpty);
    final contacts = lists
        .expand((list) => list.contactList)
        .map((id) => ls3.lastModels[id])
        .whereType<Contact>()
        .toList();
    expect(contacts.map((c) => c.userId), contains('me'));
  });

  test('acceptIncomingInvitation: копия инбокса устарела (canceled) - присоединения нет', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    await InvitationService(Repository.instance).inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );
    final invitationId = await _approveAsPartner(ls, rs, domain);

    final ls3 = FakeLocalStorage('u3');
    Repository.instance = _repoFor(ls3, rs);
    ls3.lastModels['u3'] = User(id: 'u3', name: 'Маша', storageKey: 'rs');
    final service = InvitationService(Repository.instance);
    final incoming = await service.readIncomingInvitations();
    expect(incoming.length, 1);
    expect(incoming.first.status, InvitationStatus.approved);

    // Группа отменила предложение после выдачи: каноническая запись canceled,
    // копия в инбоксе ещё approved (устройство голосовавшего не успело)
    await rs.saveRawChild('invitations/$invitationId/status', 'canceled');

    final joined = await service.acceptIncomingInvitation(invitationId);

    // Истина - каноническая запись: присоединения нет, копия обновлена
    expect(joined, isNull);
    final copy = rs.rawStorage['invitations/by-user/u3/$invitationId']!;
    expect(copy['status'], 'canceled');
    expect(ls3.lastModels[domain.id], isNull);
  });

  test('declineIncomingInvitation: approved domainJoin можно отклонить до присоединения', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    await InvitationService(Repository.instance).inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );
    final invitationId = await _approveAsPartner(ls, rs, domain);

    final ls3 = FakeLocalStorage('u3');
    Repository.instance = _repoFor(ls3, rs);
    ls3.lastModels['u3'] = User(id: 'u3', name: 'Маша', storageKey: 'rs');
    final service = InvitationService(Repository.instance);
    final incoming = await service.readIncomingInvitations();
    expect(incoming.length, 1);

    final declined = await service.declineIncomingInvitation(invitationId);

    expect(declined, isTrue);
    expect(_canonical(rs, invitationId).status, InvitationStatus.declined);
    final copy = rs.rawStorage['invitations/by-user/u3/$invitationId']!;
    expect(copy['status'], 'declined');
    // Повторное отклонение не-pending - false
    expect(await service.declineIncomingInvitation(invitationId), isFalse);
  });

  test('refreshOutgoingInvitations: автор узнаёт о declined и перестаёт ждать', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    _repoFor(ls, rs);
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    domain.participantsIds.addAll(['me', 'p2']);
    ls.lastModels[domain.id] = domain;
    final authorService = InvitationService(Repository.instance);
    final sent = await authorService.inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u3', name: 'Маша'),
    );
    expect(sent.invitation.status, InvitationStatus.pending);

    // Партнёр одобряет (выдача), приглашаемый отклоняет: каноническая
    // запись declined
    final invitationId = await _approveAsPartner(ls, rs, domain);
    final ls3 = FakeLocalStorage('u3');
    Repository.instance = _repoFor(ls3, rs);
    ls3.lastModels['u3'] = User(id: 'u3', name: 'Маша', storageKey: 'rs');
    final incoming = await InvitationService(Repository.instance).readIncomingInvitations();
    expect(incoming.single.id, invitationId);
    await InvitationService(Repository.instance).declineIncomingInvitation(invitationId);

    // Сторона автора: перечитывание исходящих подтягивает статус
    Repository.instance = _repoFor(ls, rs);
    await authorService.refreshOutgoingInvitations();
    final outgoing = authorService.outgoingInvitations();
    expect(outgoing.single.status, InvitationStatus.declined);
  });

  test('inviteToDomain: не подтверждено - локальная копия откатывается', () async {
    final ls = FakeLocalStorage('me');
    final rs = FakeRemoteStorage();
    final r = _repoFor(ls, rs);
    rs.ready = false;
    ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
    final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
    ls.lastModels[domain.id] = domain;
    final service = InvitationService(r);

    final result = await service.inviteToDomain(
      domain: domain,
      contact: Contact(userId: 'u2', name: 'Маша'),
    );

    expect(result.sent, isFalse);
    expect(result.offline, isTrue);
    // Ни исходящих, ни локальной копии - ничего не зависает
    expect(service.outgoingInvitations(), isEmpty);
    expect(ls.lastModels[result.invitation.id], isNull);
  });

  group('InvitationBloc (domain invite, шаг 30)', () {
    test('invite -> outcome sent; голос «не согласен» -> canceled, предложения пусты', () async {
      final ls = FakeLocalStorage('me');
      final rs = FakeRemoteStorage();
      final r = _repoFor(ls, rs);
      ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
      final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
      domain.participantsIds.addAll(['me', 'p2']);
      ls.lastModels[domain.id] = domain;
      final bloc = InvitationBloc(repository: r);

      bloc.add(DomainInvitationCreated(
        domain: domain,
        contact: Contact(userId: 'u3', name: 'Маша'),
      ));
      await bloc.stream
          .firstWhere((s) => s.lastSendOutcome == InvitationSendOutcome.sent);
      expect(bloc.state.lastAction, startsWith('domain_invitation_created:'));

      bloc.add(DomainProposalsRefreshRequested(domain.id));
      await bloc.stream.firstWhere((s) => s.domainProposals.isNotEmpty);
      final proposal = bloc.state.domainProposals.single;
      expect(proposal.authoredByMe, isTrue);

      bloc.add(DomainProposalVoted(
        proposal: proposal,
        domain: domain,
        approved: false,
      ));
      await bloc.stream
          .firstWhere((s) => s.lastAction == 'domain_proposal_voted:false');

      bloc.add(DomainProposalsRefreshRequested(domain.id));
      await bloc.stream.firstWhere((s) => s.domainProposals.isEmpty);
      await bloc.close();
    });

    test('офлайн: storage не готов - outcome offline, записи нет', () async {
      final ls = FakeLocalStorage('me');
      final rs = FakeRemoteStorage();
      final r = _repoFor(ls, rs);
      rs.ready = false;
      ls.lastModels['me'] = User(id: 'me', name: 'Олег', storageKey: 'rs');
      final domain = Domain(originatorId: 'me', title: 'Семья', storageKey: 'rs');
      ls.lastModels[domain.id] = domain;
      final bloc = InvitationBloc(repository: r);

      bloc.add(DomainInvitationCreated(
        domain: domain,
        contact: Contact(userId: 'u3', name: 'Маша'),
      ));
      // Офлайн-исход - типизированная ошибка (как у отправки знакомства)
      await bloc.stream.firstWhere((s) => s.error == InvitationUiError.offline);
      // Невысланное приглашение откатилось: ни канонической записи, ни исходящих
      expect(
        rs.rawStorage.keys.where((k) => k.startsWith('invitations/')),
        isEmpty,
      );
      expect(bloc.state.outgoingItems, isEmpty);
      await bloc.close();
    });
  });
}
