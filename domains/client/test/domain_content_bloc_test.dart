import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_local_storage.dart';

// Host-level test of DomainContentBloc (шаг 25, P0-6): участники строятся
// ТОЛЬКО из карточек профилей - своя из собственной User-модели, чужие из
// маскированных копий MemberProfile (чужая User-модель не читается);
// отсутствие профиля - плейсхолдер (name == null); переименование
// persists в локальное хранилище.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DomainContentBloc', () {
    late Repository repo;
    late User me;
    late Domain domain;

    setUp(() async {
      final storage = FakeLocalStorage();
      repo = Repository(localStorage: storage, remoteStorages: {});
      // linkTo() сохраняет через Repository.instance.
      Repository.instance = repo;
      repo.knownRemoteStorages.clear();
      await repo.init();

      me = User(name: 'tester');
      repo.me = me;
      // setMe сохраняет модель пользователя асинхронно (fire-and-forget).
      await Future<void>.delayed(Duration.zero);

      domain = Domain(originatorId: me.id, title: 'family');
      await repo.me.linkTo(domain);
      domain.participantsIds.addAll([me.id, 'p2', 'p3']);
      await repo.saveModel(domain);

      // Профиль p2 уже приехал; профиль p3 - нет (приедет после init).
      await repo.saveModel(MemberProfile(
        id: Exposition.profileId('p2', domain.id),
        userId: 'p2',
        name: 'Pete',
      ));
    });

    test('init builds member cards from profile copies, self first',
        () async {
      final bloc = DomainContentBloc(repository: repo, domainId: domain.id);
      bloc.add(const DomainContentInitRequested());
      await bloc.stream
          .firstWhere((state) => state.domain != null)
          .timeout(const Duration(seconds: 10));

      expect(bloc.state.domain!.title, 'family');
      final members = bloc.state.members;
      expect(members, hasLength(3));
      // Своя карточка - из собственной User-модели (читать её можно).
      expect(members[0].userId, me.id);
      expect(members[0].isSelf, isTrue);
      expect(members[0].name, me.name);
      // Чужая - из MemberProfile-копии; чужая User-модель не читается.
      expect(members[1].userId, 'p2');
      expect(members[1].isSelf, isFalse);
      expect(members[1].name, 'Pete');
      // Профиль не приехал - плейсхолдер.
      expect(members[2].userId, 'p3');
      expect(members[2].isSelf, isFalse);
      expect(members[2].name, isNull);

      await bloc.close();
    });

    test('profile arriving after init fills the placeholder on re-init',
        () async {
      final bloc = DomainContentBloc(repository: repo, domainId: domain.id);
      bloc.add(const DomainContentInitRequested());
      await bloc.stream
          .firstWhere((state) => state.domain != null)
          .timeout(const Duration(seconds: 10));
      expect(
          bloc.state.members.firstWhere((m) => m.userId == 'p3').name, isNull);

      // Профиль приезжает (в проде - синком; sync-событие с MemberProfile
      // перезапускает init). Локально слушатель не будится - dispatch вручную.
      await repo.saveModel(MemberProfile(
        id: Exposition.profileId('p3', domain.id),
        userId: 'p3',
        name: 'Ann',
      ));
      bloc.add(const DomainContentInitRequested());
      await bloc.stream.first.timeout(const Duration(seconds: 10));

      expect(
          bloc.state.members.firstWhere((m) => m.userId == 'p3').name, 'Ann');
      await bloc.close();
    });

    test('DomainRenamed changes the title and persists it', () async {
      final bloc = DomainContentBloc(repository: repo, domainId: domain.id);
      bloc.add(const DomainContentInitRequested());
      await bloc.stream
          .firstWhere((state) => state.domain != null)
          .timeout(const Duration(seconds: 10));

      bloc.add(const DomainRenamed('Renamed family'));
      await bloc.stream.first.timeout(const Duration(seconds: 10));

      expect(bloc.state.domain!.title, 'Renamed family');

      // Переименование persists: локальное хранилище - источник истины.
      final stored = repo.getModel<Domain>(domain.id);
      expect(stored, isNotNull);
      expect(stored!.title, 'Renamed family');

      await bloc.close();
    });
  });
}
