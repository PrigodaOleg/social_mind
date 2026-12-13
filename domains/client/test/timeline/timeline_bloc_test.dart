import 'dart:async' show unawaited;

import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/timeline/timeline.dart';
import 'package:kinnee/testing/memory_local_storage.dart';
import 'package:kinnee/timeline/demo_graph.dart';
import 'package:flutter_test/flutter_test.dart';

/// Repository с памятью вместо Isar: сеем список моделей синхронно
/// (MemoryLocalStorage.seed мутирует map до первого await).
class _TestRepository extends Repository {
  _TestRepository(List<Model> seed, {User? meUser})
      : super(
          localStorage: MemoryLocalStorage()..seed(seed),
          remoteStorages: const {},
        ) {
    if (meUser != null) me = meUser;
  }
}

/// Repository с демо-графом: me берётся ИЗ графа (buildDemoGraph создаёт
/// пользователя с тем же id — отдельный пустой экземпляр перезаписал бы
/// наполненный в seed).
(Repository, User) _demoRepo() {
  final models = buildDemoGraph('me');
  final me = models.firstWhere((m) => m.id == 'me') as User;
  return (_TestRepository(models, meUser: me), me);
}

/// Собрать блок, дождаться первого состояния после [TimelineInit].
Future<TimelineBloc> _readyBloc(Repository repo,
    {List<TimelineEvent> extra = const []}) async {
  final bloc = TimelineBloc(repository: repo);
  final first = bloc.stream.first;
  bloc.add(const TimelineInit());
  for (final e in extra) {
    bloc.add(e);
  }
  await first;
  // Даём очереди событий обработаться (мутации эмитят доп. состояния).
  await Future<void>.delayed(Duration.zero);
  return bloc;
}

void main() {
  group('TimelineBloc: сборка графа', () {
    test('собирает me, домены, участников и состояния демо-графа', () async {
      final (repo, _) = _demoRepo();
      final bloc = await _readyBloc(repo);
      addTearDown(bloc.close);

      final models = bloc.state.modelsById;
      expect(bloc.state.ready, isTrue);
      expect(models.keys, containsAll([
        'me',
        'domain-family',
        'domain-music',
        // участники доменов (Аня — семья, Оля/Лёв — группа)
        'user-anya',
        'user-olya',
        'user-lev',
        // события/состояния/гео-задачи
        'event-gym',
        'event-rehearsal',
        'state-sleep-me',
        'task-bread',
      ]));
    });

    test('подтягивает задачи TaskList.tasks (не в children)', () async {
      final me = User(id: 'me', name: 'Дима');
      final task = Task(id: 'task-x', title: 'Купить хлеб', originatorId: 'me')
        ..timeRange = null;
      final list = TaskList(id: 'list-1', title: 'Покупки')
        ..tasks[task.id] = task.type;
      task.parents['list-1'] = 'TaskList';
      me.children['list-1'] = list.type;
      final repo = _TestRepository([me, list, task], meUser: me);
      final bloc = await _readyBloc(repo);
      addTearDown(bloc.close);

      expect(bloc.state.modelsById.keys, containsAll(['list-1', 'task-x']));
    });

    test('пустой граф: ready=true, пустая map (главный сценарий)', () async {
      final me = User(id: 'me', name: 'Дима');
      final repo = _TestRepository([me], meUser: me);
      final bloc = await _readyBloc(repo);
      addTearDown(bloc.close);

      expect(bloc.state.ready, isTrue);
      expect(bloc.state.modelsById.keys, ['me']);
    });
  });

  group('TimelineBloc: мутации', () {
    test('EventRescheduled: переносит событие и сохраняет в хранилище',
        () async {
      final (repo, _) = _demoRepo();
      final bloc = await _readyBloc(repo);
      addTearDown(bloc.close);

      final newStart = DateTime(2026, 12, 14, 10);
      final newRange =
          TimeRange(start: newStart, end: newStart.add(const Duration(hours: 1)));
      bloc.add(TimelineEventRescheduled(id: 'event-gym', range: newRange));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // В состоянии — новый интервал.
      final gym = bloc.state.modelsById['event-gym'] as DomainEvent;
      expect(gym.timeRange, newRange);
      // В хранилище (прочитан свежий объект) — тоже.
      final stored = repo.getModel<DomainEvent>('event-gym');
      expect(stored?.timeRange, newRange);
    });

    test('SharedTaskCreated: линкует событие в me и домен, сохраняет',
        () async {
      final me = User(id: 'me', name: 'Дима');
      final domain = Domain(
        id: 'domain-family',
        title: 'Семья',
        originatorId: 'me',
        participantsIds: [me.id],
      );
      me.domainsIds.add(domain.id);
      me.children[domain.id] = domain.type;
      domain.parents[me.id] = 'User';
      final repo = _TestRepository([me, domain], meUser: me);
      final bloc = await _readyBloc(repo);
      addTearDown(bloc.close);

      final start = DateTime(2026, 12, 14, 15);
      final ev = DomainEvent(
        id: 'event-shared-1',
        title: 'Ужин всей семьёй',
        originatorId: 'me',
        timeRange: TimeRange(start: start, end: start.add(const Duration(hours: 2))),
        participantIds: [me.id],
      );
      bloc.add(TimelineSharedTaskCreated(event: ev, domainId: domain.id));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // Связи: me.children + domain.children + ev.parents.
      final meNow = bloc.state.modelsById['me'] as User;
      final domainNow = bloc.state.modelsById['domain-family'] as Domain;
      expect(meNow.children['event-shared-1'], 'DomainEvent');
      expect(domainNow.children['event-shared-1'], 'DomainEvent');
      final saved = repo.getModel<DomainEvent>('event-shared-1');
      expect(saved, isNotNull);
      expect(saved?.parents['domain-family'], 'Domain');
      // После пересборки событие в состоянии.
      expect(bloc.state.modelsById['event-shared-1'], isNotNull);
    });
  });
}
