import 'dart:async';
import 'dart:convert';

import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/invitation/invitation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_local_storage.dart';

/// Управляемый транспорт для тестов честного исхода отправки (P0-8):
/// [saveRawResult]/[ready] переключают «офлайн» и «отказ записи».
/// readRawPrefix подставляет id из ключа узла - как реальный FirebaseStorage
/// (легаси-приглашения без поля id, см. withRemoteChildId).
class ControllableRemoteStorage extends RemoteStorage {
  bool ready = true;
  bool saveRawResult = true;

  /// События соединения (как .info/connected у Firebase) - для тестов
  /// автообновления инбокса (#190). Broadcast: подписка bloc'а живет
  /// вместе с экраном и снимается в его close().
  final StreamController<bool> connectionController = StreamController<bool>.broadcast();

  @override
  Stream<bool> get connection => connectionController.stream;

  final Map<String, Model> lastModels = {};
  final Map<String, Map<String, dynamic>> rawStorage = {};

  @override
  bool get isReady => ready;

  @override
  Future<bool> saveRaw(String path, Map<String, dynamic> json, {bool merge = false}) async {
    if (!saveRawResult) return false;
    rawStorage[path] = merge ? {...?rawStorage[path], ...json} : json;
    return true;
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    // Как в FakeRemoteStorage collaboration_test: значение к ближайшему
    // существующему родительскому пути.
    final segments = path.split('/');
    for (var depth = segments.length - 1; depth > 0; depth--) {
      final target = rawStorage[segments.sublist(0, depth).join('/')];
      if (target == null) continue;
      Map<dynamic, dynamic> node = target;
      for (final key in segments.sublist(depth, segments.length - 1)) {
        final child = node[key];
        node = child is Map ? child : (node[key] = <String, dynamic>{});
      }
      node[segments.last] = value;
      return true;
    }
    return false;
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async => rawStorage[path];

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    return [
      for (final e in rawStorage.entries)
        if (e.key.startsWith(pathPrefix)) withRemoteChildId(Map<String, dynamic>.from(e.value), e.key.split('/').last),
    ];
  }

  @override
  Future<dynamic> getItem({required String id}) async => lastModels[id];

  @override
  Future<int> saveItems(Map<String, dynamic> items, {Map<String, Map<String, Set<String>>> deletions = const {}}) async {
    for (final item in items.values) {
      if (item is Model) lastModels[item.id] = item;
    }
    return items.length;
  }
}

Repository _repo({
  required FakeLocalStorage storage,
  required ControllableRemoteStorage remote,
  required String meId,
}) {
  final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
  Repository.instance = r;
  final me = User(id: meId, name: 'Me', storageKey: 'rs');
  storage.storedModels[meId] = me;
  r.myId = meId;
  return r;
}

/// Ждать состояние bloc (обработчики событий асинхронны).
Future<InvitationState> waitState(InvitationBloc bloc, bool Function(InvitationState) predicate) async {
  for (var i = 0; i < 200; i++) {
    if (predicate(bloc.state)) return bloc.state;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('bloc never reached the expected state; lastAction=${bloc.state.lastAction} error=${bloc.state.error}');
}

Invitation _incoming(String id, {String originator = 'user2', InvitationStatus status = InvitationStatus.pending}) {
  return Invitation(
    id: id,
    originatorId: originator,
    inviteeId: 'me',
    invitationType: InvitationType.acquaintance,
    status: status,
    title: 'Знакомство с User Два',
  );
}

/// domainJoin-копия в инбоксе (approved после кворума, шаг 30).
Invitation _join(String id, {String domain = 'dom1', InvitationStatus status = InvitationStatus.approved}) {
  return Invitation(
    id: id,
    originatorId: 'user2',
    inviteeId: 'me',
    invitationType: InvitationType.domainJoin,
    status: status,
    domainId: domain,
    storageKey: 'rs',
    title: 'Дом $domain',
    description: 'User Два',
  );
}

/// Валидный клиентский UUID v4 для QR-фикстур: parseAcquaintanceQr
/// валидирует формат userId (issue #190). Публичный - используется и в
/// invitation_page_test.dart.
const testInitiatorId = '123e4567-e89b-42d3-a456-426614174000';

void main() {
  group('Send outcome (P0-8)', () {
    test('server confirm - sent, invitation written to initiator inbox', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      remote.lastModels['initiator1'] = User(id: 'initiator1', name: 'Инициатор');

      final result = await InvitationService(r).sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: 'rs',
        storageInstance: 'closers-cd24f',
      );

      expect(result.sent, isTrue);
      expect(result.offline, isFalse);
      expect(result.confirmed, {'rs'});
      expect(remote.rawStorage.containsKey('invitations/by-user/initiator1/${result.invitation.id}'), isTrue);
    });

    test('offline (storage not ready) - not sent, offline reason', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..ready = false..saveRawResult = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');

      final result = await InvitationService(r).sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: 'rs',
        storageInstance: '',
      );

      expect(result.sent, isFalse);
      expect(result.offline, isTrue);
      expect(result.confirmed, isEmpty);
      // Приглашение не теряется: сохранено локально - данные формы не
      // пропали, повторная попытка возможна.
      expect(storage.storedModels[result.invitation.id], isA<Invitation>());
    });

    test('ready storage but write unconfirmed - not sent, NOT offline reason', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..saveRawResult = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');

      final result = await InvitationService(r).sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: 'rs',
        storageInstance: '',
      );

      expect(result.sent, isFalse);
      expect(result.offline, isFalse, reason: 'storage is ready: «нет сети» было бы ложью');
    });

    test('no connected storages - offline', () async {
      final storage = FakeLocalStorage();
      final r = Repository(localStorage: storage, remoteStorages: {});
      Repository.instance = r;
      final me = User(id: 'me', name: 'Me');
      storage.storedModels['me'] = me;
      r.myId = 'me';

      final result = await InvitationService(r).sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: '',
        storageInstance: '',
      );

      expect(result.sent, isFalse);
      expect(result.offline, isTrue);
    });

    test('bloc reports honest outcome and acquaintance_sent lastAction', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      remote.lastModels[testInitiatorId] = User(id: testInitiatorId, name: 'Инициатор');
      final bloc = InvitationBloc(repository: r);

      final qr = buildAcquaintanceQrUrl(userId: testInitiatorId, name: 'Инициатор', storageKey: 'rs');
      bloc.add(AcquaintanceQrScanned(qr));
      final state = await waitState(bloc, (s) => s.lastAction?.startsWith('acquaintance_sent') == true);

      expect(state.lastSendOutcome, InvitationSendOutcome.sent);
      expect(state.error, isNull);
      // Исходящие пополнились списком (P1-16) без перезахода на экран.
      expect(state.outgoingItems, hasLength(1));
      expect(state.outgoingItems.first.isPending, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });

    test('bloc: offline send - honest offline outcome, form data kept in UI', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..ready = false..saveRawResult = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final bloc = InvitationBloc(repository: r);

      final qr = buildAcquaintanceQrUrl(userId: testInitiatorId, name: 'Инициатор', storageKey: 'rs');
      bloc.add(AcquaintanceQrScanned(qr));
      final state = await waitState(bloc, (s) => s.lastSendOutcome != null);

      expect(state.lastSendOutcome, InvitationSendOutcome.offline);
      expect(state.error, isNull, reason: 'офлайн - не ошибка, а честный исход с кнопкой повтора');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });
  });

  group('Incoming one by one (P0-9)', () {
    test('accept by id: first accepted, second stays pending', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final inv1 = _incoming('inv1');
      final inv2 = _incoming('inv2', originator: 'user3');
      await remote.saveRaw('invitations/by-user/me/inv1', inv1.toJson());
      await remote.saveRaw('invitations/by-user/me/inv2', inv2.toJson());
      remote.lastModels['user2'] = User(id: 'user2', name: 'User Два');
      remote.lastModels['user3'] = User(id: 'user3', name: 'User Три');

      final domain = await service.acceptIncomingInvitation('inv1');
      expect(domain, isNotNull);
      expect(domain!.participantsIds, containsAll(['me', 'user2']));

      final incoming = await service.readIncomingInvitations();
      // Канон списка «Входящие» (#190): accepted - история, карточка ушла;
      // Второе приглашение НЕ принято вслепую: решение по нему отдельное.
      expect(incoming, hasLength(1));
      expect(incoming.single.id, 'inv2');
      expect(incoming.single.status, InvitationStatus.pending);
    });

    test('idempotency guard: repeated accept returns null, no duplicate domain', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final inv1 = _incoming('inv1');
      await remote.saveRaw('invitations/by-user/me/inv1', inv1.toJson());
      remote.lastModels['user2'] = User(id: 'user2', name: 'User Два');

      expect(await service.acceptIncomingInvitation('inv1'), isNotNull);
      // Повторный тап не дублирует домен.
      expect(await service.acceptIncomingInvitation('inv1'), isNull);
      final domains = storage.storedModels.values.whereType<Domain>().where((d) => !d.isPersonal).toList();
      expect(domains, hasLength(1));
    });

    test('decline acquaintance: declined in inbox copy and local model, repeat is no-op', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final inv1 = _incoming('inv1');
      await remote.saveRaw('invitations/by-user/me/inv1', inv1.toJson());

      expect(await service.declineIncomingInvitation('inv1'), isTrue);

      final stored = await remote.readRaw('invitations/by-user/me/inv1');
      expect(stored!['status'], 'declined');
      final local = storage.storedModels['inv1'] as Invitation;
      expect(local.status, InvitationStatus.declined);
      // Повторное отклонение - no-op (только pending обрабатывается).
      expect(await service.declineIncomingInvitation('inv1'), isFalse);
    });

    test('decline domainJoin: status in BOTH canonical copy and inbox copy', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final join = Invitation(
        id: 'join1',
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.domainJoin,
        domainId: 'dom1',
        storageKey: 'rs',
        title: 'Приглашение в домен X',
      );
      // Каноническая копия (ее создал автор) + копия в инбоксе.
      await remote.saveRaw('invitations/join1', join.toJson());
      await remote.saveRaw('invitations/by-user/me/join1', join.toJson());

      expect(await service.declineIncomingInvitation('join1'), isTrue);

      final canonical = await remote.readRaw('invitations/join1');
      expect(canonical!['status'], 'declined');
      final inbox = await remote.readRaw('invitations/by-user/me/join1');
      expect(inbox!['status'], 'declined');
    });

    test('decline skips non-pending (guard идемпотентности)', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final inv1 = _incoming('inv1', status: InvitationStatus.approved);
      await remote.saveRaw('invitations/by-user/me/inv1', inv1.toJson());

      // approved (после кворума) не обрабатывается - ни accept, ни decline.
      expect(await service.declineIncomingInvitation('inv1'), isFalse);
      final stored = await remote.readRaw('invitations/by-user/me/inv1');
      expect(stored!['status'], 'approved');
      expect(await service.acceptIncomingInvitation('inv1'), isNull);
    });

    test('accept unknown/foreign invitation id - null', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final foreign = Invitation(
        id: 'other',
        originatorId: 'user2',
        inviteeId: 'not-me',
        title: 'Знакомство с User Два',
      );
      await remote.saveRaw('invitations/by-user/me/other', foreign.toJson());

      expect(await service.acceptIncomingInvitation('missing'), isNull);
      expect(await service.acceptIncomingInvitation('other'), isNull);
    });
  });

  group('Actionable incoming list (#190)', () {
    test('list shows only actionable: pending + approved domainJoin', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      // Actionable: pending-знакомство + approved domainJoin (кворум).
      await remote.saveRaw('invitations/by-user/me/a1', _incoming('a1').toJson());
      await remote.saveRaw('invitations/by-user/me/j1', _join('j1').toJson());
      // История решений - во «Входящих» не показывается (раньше висела
      // вечно, issue #190 F1).
      await remote.saveRaw('invitations/by-user/me/a2', _incoming('a2', originator: 'user3', status: InvitationStatus.accepted).toJson());
      await remote.saveRaw('invitations/by-user/me/a3', _incoming('a3', originator: 'user4', status: InvitationStatus.declined).toJson());
      await remote.saveRaw('invitations/by-user/me/j2', _join('j2', domain: 'dom2', status: InvitationStatus.canceled).toJson());

      final incoming = await service.readIncomingInvitations();
      expect(incoming.map((i) => i.id).toSet(), {'a1', 'j1'});
    });

    test('approved duplicates of one domain collapse into one card', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      // Прод #190 (кейс Ольги): 3 approved-дубликата ОДНОГО домена с
      // разными id - раньше три карточки с кнопкой «Принять».
      await remote.saveRaw('invitations/by-user/me/d1', _join('d1', domain: 'dom1').toJson());
      await remote.saveRaw('invitations/by-user/me/d2', _join('d2', domain: 'dom1').toJson());
      await remote.saveRaw('invitations/by-user/me/d3', _join('d3', domain: 'dom1').toJson());
      // Другой домен - отдельное предложение, своя карточка.
      await remote.saveRaw('invitations/by-user/me/e1', _join('e1', domain: 'dom2').toJson());

      final incoming = await service.readIncomingInvitations();
      expect(incoming, hasLength(2));
      expect(incoming.map((i) => i.domainId).toSet(), {'dom1', 'dom2'});
    });

    test('stale pending acquaintance heals to accepted and disappears', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      // Знакомство с user2 уже состоялось: домен и контакт есть (прод
      // #190: pending-дубликат от уже знакомого отправителя выглядел
      // живой карточкой при идемпотентном тапе).
      remote.lastModels['user2'] = User(id: 'user2', name: 'User Два');
      await service.createMutualDomain(otherUserId: 'user2', otherUserName: 'User Два');
      await remote.saveRaw('invitations/by-user/me/stale1', _incoming('stale1').toJson());
      // Свежее знакомство от третьего лица - остаётся actionable.
      await remote.saveRaw('invitations/by-user/me/fresh', _incoming('fresh', originator: 'user5').toJson());

      final incoming = await service.readIncomingInvitations();
      expect(incoming.map((i) => i.id), ['fresh']);

      // Дозапись статуса в копию инбокса (_syncInboxStatus-путём):
      // легаси-копия затихает без миграций, повторный accept не создает
      // дубликат домена.
      final stored = await remote.readRaw('invitations/by-user/me/stale1');
      expect(stored!['status'], 'accepted');
    });

    test('stale approved domainJoin (domain already joined) heals too', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      // Домен уже в domainsIds - присоединение состоялось (возможно, через
      // дубликат карточки): копии этого domainJoin больше не actionable.
      (storage.storedModels['me'] as User).domainsIds.add('dom9');
      await remote.saveRaw('invitations/by-user/me/sj1', _join('sj1', domain: 'dom9').toJson());
      await remote.saveRaw('invitations/by-user/me/ok1', _join('ok1', domain: 'dom10').toJson());

      final incoming = await service.readIncomingInvitations();
      expect(incoming.map((i) => i.id), ['ok1']);
      final stored = await remote.readRaw('invitations/by-user/me/sj1');
      expect(stored!['status'], 'accepted');
    });
  });

  group('Legacy invitations without id', () {
    test('readIncomingInvitations injects id from node key', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final json = _incoming('whatever').toJson()..remove('id');
      await remote.saveRaw('invitations/by-user/me/legacy1', json);

      final incoming = await service.readIncomingInvitations();
      expect(incoming, hasLength(1));
      expect(incoming.first.id, 'legacy1');
    });

    test('legacy invitation is accepted by node-key id', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      final json = _incoming('whatever').toJson()..remove('id');
      await remote.saveRaw('invitations/by-user/me/legacy1', json);
      remote.lastModels['user2'] = User(id: 'user2', name: 'User Два');

      final domain = await service.acceptIncomingInvitation('legacy1');
      expect(domain, isNotNull);
      final stored = await remote.readRaw('invitations/by-user/me/legacy1');
      expect(stored!['status'], 'accepted');
    });
  });

  group('Outgoing list (P1-16)', () {
    test('sent invitation listed as pending and survives service restart', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      remote.lastModels['initiator1'] = User(id: 'initiator1', name: 'Инициатор');
      await InvitationService(r).sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: 'rs',
        storageInstance: '',
      );

      final listed = InvitationService(r).outgoingInvitations();
      expect(listed, hasLength(1));
      expect(listed.first.status, InvitationStatus.pending);
      expect(listed.first.inviteeId, 'initiator1');
      // Имя получателя - из контакта, созданного при отправке.
      expect(InvitationService(r).contactNameFor('initiator1'), 'Инициатор');
    });

    test('status update is visible after the local model changes (sync)', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      remote.lastModels['initiator1'] = User(id: 'initiator1', name: 'Инициатор');
      await service.sendAcquaintanceInvitation(
        initiatorId: 'initiator1',
        initiatorName: 'Инициатор',
        storageKey: 'rs',
        storageInstance: '',
      );

      // Синк обновил локальную копию (domainJoin приходит через реестр
      // домена; здесь имитируем этот канал напрямую в хранилище).
      final model = storage.storedModels.values.whereType<Invitation>().first;
      await storage.storeItems({model.id: model.copyWith(status: InvitationStatus.approved)});

      final listed = InvitationService(r).outgoingInvitations();
      expect(listed.first.status, InvitationStatus.approved);
    });
  });

  group('Offline honesty for incoming (same class as P0-8)', () {
    test('canReadIncoming: false without ready storage, true with one', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..ready = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final service = InvitationService(r);
      expect(service.canReadIncoming(), isFalse);
      remote.ready = true;
      expect(service.canReadIncoming(), isTrue);
    });

    test('offline refresh keeps the loaded list and reports load failure', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      await remote.saveRaw('invitations/by-user/me/inv1', _incoming('inv1').toJson());
      final bloc = InvitationBloc(repository: r);
      bloc.add(const IncomingInvitationsRefreshRequested());
      await waitState(bloc, (s) => s.incomingItems.isNotEmpty && !s.incomingLoading);

      // «Сеть пропала» - повторное обновление не превращает список в пустой.
      remote.ready = false;
      bloc.add(const IncomingInvitationsRefreshRequested());
      final state = await waitState(bloc, (s) => s.incomingLoadFailed);

      expect(state.incomingItems, hasLength(1), reason: 'офлайн не стирает уже загруженный список');
      expect(state.incomingLoading, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });

    test('offline accept tap - typed offline error, invitation untouched', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..ready = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      await remote.saveRaw('invitations/by-user/me/inv1', _incoming('inv1').toJson());
      final bloc = InvitationBloc(repository: r);

      bloc.add(const IncomingInvitationAccepted('inv1'));
      final state = await waitState(bloc, (s) => s.error != null);

      expect(state.error, InvitationUiError.offline);
      // Офлайн-тап не принял приглашение молча.
      final stored = await remote.readRaw('invitations/by-user/me/inv1');
      expect(stored!['status'], 'pending');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });
  });

  group('InvitationBloc lists', () {
    test('refresh loads incoming items with sender names and statuses', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      await remote.saveRaw('invitations/by-user/me/inv1', _incoming('inv1').toJson());
      final bloc = InvitationBloc(repository: r);

      bloc.add(const IncomingInvitationsRefreshRequested());
      final state = await waitState(bloc, (s) => s.incomingItems.isNotEmpty && !s.incomingLoading);

      expect(state.incomingItems, hasLength(1));
      // Имя отправителя - из me.name отправителя в title, без префикса.
      expect(state.incomingItems.first.displayName, 'User Два');
      expect(state.incomingItems.first.isPending, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });

    test('accept event updates the card status in place (mini-update, P1-16)', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      await remote.saveRaw('invitations/by-user/me/inv1', _incoming('inv1').toJson());
      // inv2 - от ДРУГОГО отправителя (user3): два pending-знакомства одного
      // originator'а - одно предложение, список схлопывает их в одну
      // карточку (канон #190); latent-баг фикстуры без originator'а
      // всплыл именно на схлопывании.
      await remote.saveRaw('invitations/by-user/me/inv2', _incoming('inv2', originator: 'user3').toJson());
      remote.lastModels['user2'] = User(id: 'user2', name: 'User Два');
      remote.lastModels['user3'] = User(id: 'user3', name: 'User Три');
      final bloc = InvitationBloc(repository: r);

      bloc.add(const IncomingInvitationsRefreshRequested());
      await waitState(bloc, (s) => s.incomingItems.length == 2 && !s.incomingLoading);

      bloc.add(const IncomingInvitationAccepted('inv1'));
      // Ждём именно пост-refresh состояние: карточка inv1 ушла из списка.
      final state = await waitState(
        bloc,
        (s) =>
            s.lastAction == 'acquaintance_accepted:inv1' &&
            s.incomingItems.isNotEmpty &&
            s.incomingItems.every((i) => i.invitation.id != 'inv1'),
      );

      // Обратная связь тапа (P1-16, канон #190): обработанная карточка
      // уходит из «Входящих» (accepted - история), исход тапа виден по
      // lastAction и createdDomains; вторая остаётся actionable.
      expect(state.incomingItems.single.invitation.id, 'inv2');
      expect(state.createdDomains, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });

    test('decline event updates the card status in place', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      await remote.saveRaw('invitations/by-user/me/inv1', _incoming('inv1').toJson());
      final bloc = InvitationBloc(repository: r);
      bloc.add(const IncomingInvitationsRefreshRequested());
      await waitState(bloc, (s) => s.incomingItems.isNotEmpty && !s.incomingLoading);

      bloc.add(const IncomingInvitationDeclined('inv1'));
      // Пост-refresh: declined-карточка ушла из списка (канон #190).
      final state = await waitState(
        bloc,
        (s) => s.lastAction == 'invitation_declined:inv1' && s.incomingItems.isEmpty,
      );

      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });

    test('invalid QR - typed error, not a raw string (P2-10)', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage();
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final bloc = InvitationBloc(repository: r);

      bloc.add(const AcquaintanceQrScanned('garbage not a qr'));
      final state = await waitState(bloc, (s) => s.error != null);

      expect(state.error, InvitationUiError.invalidQr);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });

    test('init loads empty lists without connected storages', () async {
      final storage = FakeLocalStorage();
      final r = Repository(localStorage: storage, remoteStorages: {});
      Repository.instance = r;
      storage.storedModels['me'] = User(id: 'me', name: 'Me');
      r.myId = 'me';
      final bloc = InvitationBloc(repository: r);

      bloc.add(const InvitationStateInitRequested());
      // Хендлер асинхронный (init + перечитывание списков): даём ему
      // завершиться до close(), чтобы emit-after-close не бросил.
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(bloc.state.myId, 'me');
      expect(bloc.state.incomingItems, isEmpty);
      expect(bloc.state.outgoingItems, isEmpty);
      expect(bloc.state.incomingLoading, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await bloc.close();
    });
  });

  group('Inbox auto-refresh on transport readiness (#190)', () {
    test('readiness false→true re-reads the inbox without manual refresh', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..ready = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final bloc = InvitationBloc(repository: r);
      bloc.add(const InvitationStateInitRequested());

      // Открытие экрана в окне неготовности транспорта (гонка логина,
      // #190): честная неудача, а не «пусто».
      final failed = await waitState(bloc, (s) => s.incomingLoadFailed);
      expect(failed.incomingItems, isEmpty);

      // Партнёр записал приглашение в инбокс; транспорт поднялся -
      // событие соединения хранилища. «Обновить» не нажимаем.
      await remote.saveRaw('invitations/by-user/me/inv190', _incoming('inv190').toJson());
      remote.ready = true;
      remote.connectionController.add(true);

      final refreshed = await waitState(
        bloc,
        (s) => s.incomingItems.any((i) => i.invitation.id == 'inv190'),
      );
      expect(refreshed.incomingLoadFailed, isFalse);
      await bloc.close();
    });

    test('sync activity change re-reads the inbox (auth race window)', () async {
      final storage = FakeLocalStorage();
      final remote = ControllableRemoteStorage()..ready = false;
      final r = _repo(storage: storage, remote: remote, meId: 'me');
      final bloc = InvitationBloc(repository: r);
      bloc.add(const InvitationStateInitRequested());
      await waitState(bloc, (s) => s.incomingLoadFailed);

      await remote.saveRaw('invitations/by-user/me/inv190b', _incoming('inv190b', originator: 'user3').toJson());
      remote.ready = true;
      // Исход цикла синка после завершения авторизации: любое изменение
      // состояния активности проверяет готовность транспорта (реальный
      // цикл не гоняем - setSyncActivityForTest).
      r.setSyncActivityForTest(const SyncActivity.syncing());

      final refreshed = await waitState(
        bloc,
        (s) => s.incomingItems.any((i) => i.invitation.id == 'inv190b'),
      );
      expect(refreshed.incomingLoadFailed, isFalse);
      await bloc.close();
    });
  });
}

/// Собрать QR-URL знакомства так же, как это делает InvitationService.
String buildAcquaintanceQrUrl({required String userId, required String name, required String storageKey}) {
  final payload = {
    'type': 'acquaintance',
    'userId': userId,
    'name': name,
    'storageKey': storageKey,
    'storageInstance': '',
  };
  final d = base64Url.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
  return '$acquaintanceLinkBaseUrl?d=$d';
}
