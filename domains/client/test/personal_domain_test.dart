import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';

// # Личный домен (шаг 16, D3/D4): обычный домен с isPersonal, контейнер
// «Неразобранные мысли» внутри. Repository без удаленных хранилищ -
// проверки локальной пачки создания, детерминированного выбора и запрета
// приглашения (D19). Repository.ensurePersonalDomain - extension из
// lib/repository/repository/personal_domain.dart (part).

Repository _repo() {
  final repo = Repository(localStorage: MemoryLocalStorage());
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  return repo;
}

void main() {
  test('без пользователя personalDomain() null (старт до входа)', () {
    // WorkshopBloc пересобирается на старте приложения до логина -
    // personalDomain не должен бросать StateError (e2e-web/patrol).
    final repo = Repository(localStorage: MemoryLocalStorage());
    repo.late = false;
    expect(repo.myId, isNull);
    expect(repo.personalDomain(), isNull);
    expect(repo.thoughtInboxOf(null), isNull);
  });

  test('первый захват: домен isPersonal + контейнер + мысль + me одной пачкой',
      () async {
    final repo = _repo();
    final thought = RawThought(
      source: RawThought.sourceText,
      status: RawThought.statusTranscribed,
      text: 'Купить хлеба',
    );

    final result = await repo.ensurePersonalDomain(
      title: 'Личное',
      child: thought,
    );

    expect(result.createdDomain, isTrue);
    expect(result.domain.isPersonal, isTrue);
    expect(result.domain.title, 'Личное');
    // Участник - только владелец.
    expect(result.domain.participantsIds, ['me']);
    // Адрес хранилища явно (как createMutualDomain).
    expect(result.domain.storageKey, 'remote1');
    expect(repo.me.domainStorages[result.domain.id], 'remote1');
    // Домен в domainsIds (User.link(to: Domain)), children не тронуты.
    expect(repo.me.domainsIds, contains(result.domain.id));
    expect(repo.me.children.containsKey(result.domain.id), isFalse);
    // Контейнер - ребёнок домена с детерминированным id.
    expect(result.inbox.id, ThoughtInbox.idFor(result.domain.id));
    expect(result.domain.children[result.inbox.id], 'ThoughtInbox');
    expect(result.inbox.parents[result.domain.id], 'Domain');
    // Мысль - ребёнок контейнера, всё в локальном хранилище.
    expect(result.inbox.children[thought.id], 'RawThought');
    expect(thought.parents[result.inbox.id], 'ThoughtInbox');
    expect(repo.getModel<Domain>(result.domain.id), isNotNull);
    expect(repo.getModel<ThoughtInbox>(result.inbox.id), isNotNull);
    expect(repo.getModel<RawThought>(thought.id), isNotNull);
    // thoughtInboxOf находит контейнер по домену.
    final found = repo.thoughtInboxOf(result.domain);
    expect(found?.id, result.inbox.id);
  });

  test('повторный захват домен не пересоздаёт', () async {
    final repo = _repo();
    final first = await repo.ensurePersonalDomain(
      title: 'Личное',
      child: RawThought(source: RawThought.sourceText, text: 'а'),
    );
    final second = await repo.ensurePersonalDomain(
      title: 'Другое',
      child: RawThought(source: RawThought.sourceText, text: 'б'),
    );

    expect(second.createdDomain, isFalse);
    expect(second.domain.id, first.domain.id);
    expect(second.inbox.id, first.inbox.id);
    // Домен у пользователя один, мыслей в контейнере две.
    final personal = repo.personalDomain()!;
    expect(personal.id, first.domain.id);
    final inbox = repo.thoughtInboxOf(personal)!;
    expect(inbox.children.keys, hasLength(2));
  });

  test('без мысли ensurePersonalDomain только готовит контейнер', () async {
    final repo = _repo();
    final first = await repo.ensurePersonalDomain(title: 'Личное');
    expect(first.createdDomain, isTrue);
    final again = await repo.ensurePersonalDomain(title: 'Личное');
    expect(again.createdDomain, isFalse);
    expect(again.domain.id, first.domain.id);
    expect(again.inbox.id, first.inbox.id);
    expect(again.inbox.children, isEmpty);
  });

  test('два личных домена - детерминированный выбор первого по id', () async {
    final repo = _repo();
    final storage = repo.localStorage as MemoryLocalStorage;
    // Гонка первых захватов на двух устройствах (R11): два личных домена.
    final d1 = Domain(
      id: 'aaa-personal',
      title: 'Личное',
      originatorId: 'me',
      isPersonal: true,
      participantsIds: ['me'],
    );
    d1.link(from: repo.me);
    repo.me.domainsIds.add(d1.id);
    final d2 = Domain(
      id: 'zzz-personal',
      title: 'Личное',
      originatorId: 'me',
      isPersonal: true,
      participantsIds: ['me'],
    );
    d2.link(from: repo.me);
    repo.me.domainsIds.add(d2.id);
    storage.seed([d1, d2, repo.me]);

    final chosen = repo.personalDomain()!;
    // По id, детерминированно на любом устройстве.
    expect(chosen.id, 'aaa-personal');

    // Новый захват едет в выбранный домен; второй остаётся обычным.
    final result = await repo.ensurePersonalDomain(
      title: 'Личное',
      child: RawThought(source: RawThought.sourceText, text: 'т'),
    );
    expect(result.domain.id, 'aaa-personal');
    expect(result.createdDomain, isFalse);
  });

  test('личный домен без контейнера: контейнер добавляется при захвате',
      () async {
    final repo = _repo();
    final storage = repo.localStorage as MemoryLocalStorage;
    // Домен, созданный вручную с флагом (или старой версией): контейнера нет.
    final domain = Domain(
      id: 'manual-personal',
      title: 'Личное',
      originatorId: 'me',
      isPersonal: true,
      participantsIds: ['me'],
      storageKey: 'remote1',
    );
    domain.link(from: repo.me);
    repo.me.domainsIds.add(domain.id);
    repo.me.domainStorages[domain.id] = 'remote1';
    storage.seed([domain, repo.me]);

    expect(repo.thoughtInboxOf(domain), isNull);
    final result = await repo.ensurePersonalDomain(
      title: 'Личное',
      child: RawThought(source: RawThought.sourceText, text: 'т'),
    );
    expect(result.createdDomain, isFalse);
    expect(result.inbox.id, ThoughtInbox.idFor('manual-personal'));
    expect(result.domain.children[result.inbox.id], 'ThoughtInbox');
  });

  test('inviteToDomain на личном домене бросает StateError (D19)', () {
    final repo = _repo();
    final personal = Domain(
      id: 'personal-1',
      title: 'Личное',
      originatorId: 'me',
      isPersonal: true,
      participantsIds: ['me'],
    );
    personal.link(from: repo.me);
    final service = InvitationService(repo);
    expect(
      () => service.inviteToDomain(
        domain: personal,
        contact: Contact(userId: 'u2'),
      ),
      throwsStateError,
    );
  });

  test('обычный домен не ловит запрет личного (запрет только по isPersonal)',
      () async {
    final repo = _repo();
    final shared = Domain(
      title: 'Общий',
      originatorId: 'me',
      participantsIds: ['me'],
    );
    shared.link(from: repo.me);
    final service = InvitationService(repo);
    // Отказы сети/хранилищ в тесте без remote - не наш предмет; проверяем
    // ровно то, что обычный домен не получает StateError про личный домен.
    try {
      await service.inviteToDomain(
        domain: shared,
        contact: Contact(userId: 'u2'),
      );
    } on StateError catch (error) {
      fail('обычный домен не должен ловить запрет личного: $error');
    } catch (_) {
      // прочие отказы (нет сети) - вне этого теста
    }
  });
}
