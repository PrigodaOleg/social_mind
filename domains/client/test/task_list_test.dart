import 'package:flutter/material.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/task_list/task_list.dart';
import 'testing/memory_local_storage.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/task_list.dart';
import 'package:flutter_test/flutter_test.dart';

/// Фейковый Repository: локальное хранилище в памяти (как в тестах
/// таймлайна). me берётся ИЗ графа: пустой set me перезаписал бы сеянного.
class FakeRepository extends Repository {
  factory FakeRepository.withModels(List<Model> models, String meId) {
    final store = MemoryLocalStorage()..seed(models);
    final repo = FakeRepository._(store);
    repo.me = store.getItem(id: meId) as User? ?? User(id: meId, name: 'Я');
    return repo;
  }

  FakeRepository._(MemoryLocalStorage store)
      : _store = store,
        super(
          localStorage: store,
          remoteStorages: const {},
        );

  final MemoryLocalStorage _store;

  /// Чтение сохранённой модели (проверки мутаций в тестах).
  Model? item(String id) => _store.getItem(id: id);
}

List<Model> buildGraph(String meId) {
  final me = User(id: meId, name: 'Дима');
  final olya = User(id: 'u2', name: 'Оля');
  final domain = Domain(
    id: 'domain-1',
    title: 'Дом',
    originatorId: meId,
    participantsIds: [meId, 'u2'],
  );
  domain.parents[meId] = 'User';
  me.children['domain-1'] = 'Domain';
  final list = TaskList(id: 'list-1', title: 'Дела');
  list.parents['domain-1'] = 'Domain';
  domain.children['list-1'] = 'TaskList';
  final task =
      Task(id: 'task-1', title: 'Купить хлеб', originatorId: meId);
  list.addTask(task);
  return [me, olya, domain, list, task];
}

void main() {
  group('TaskListBloc: TaskDetailsSaved', () {
    test('исполнитель, дедлайн и время сохраняются в Repository', () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      final task = bloc.state.tasks['task-1']!;
      final due = DateTime(2026, 12, 20, 18);
      final range = TimeRange(
        start: DateTime(2026, 12, 15, 10),
        end: DateTime(2026, 12, 15, 11),
      );
      bloc.add(TaskDetailsSaved(
        task: task,
        executorId: 'u2',
        dueAt: due,
        timeRange: range,
        participantIds: const ['u2'],
      ));
      final updated = await bloc.stream
          .firstWhere((s) => s.tasks['task-1']?.executorId == 'u2');
      expect(updated.tasks['task-1']!.executorId, 'u2');

      final saved = repo.item('task-1') as Task;
      expect(saved.executorId, 'u2');
      expect(saved.participantIds, contains('u2'));
      expect(saved.dueAt, due);
      expect(saved.timeRange!.start, range.start);
      expect(saved.timeRange!.end, range.end);
      // Связи перенесены копией (маршрут синхронизации идёт по parents
      // к кластеру домена — копия без связей писалась бы сиротой).
      expect(saved.parents['list-1'], 'TaskList');
      await bloc.close();
    });

    test('timeRange -> задача выходит из бэклога', () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      expect(bloc.state.tasks['task-1']!.inBacklog, isTrue);
      final task = bloc.state.tasks['task-1']!;
      final start = DateTime(2026, 12, 15, 10);
      bloc.add(TaskDetailsSaved(
        task: task,
        timeRange: TimeRange(
          start: start,
          end: start.add(const Duration(hours: 1)),
        ),
      ));
      await bloc.stream.firstWhere(
          (s) => s.tasks['task-1']?.timeRange != null);
      expect((repo.item('task-1') as Task).inBacklog, isFalse);
      await bloc.close();
    });
  });

  group('TaskListBloc: кандидаты в исполнители', () {
    test('init подписывает User-модели участников домена на синк', () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      // Пикер исполнителя строится из локального кэша. Без подписки
      // (subscribeToSync при subscriberId == null молча не подписывается)
      // чужая User-модель никогда не скачивается - пикер показывает только «Я».
      expect(repo.incomingSyncIds['u2'], isNotNull);
      await bloc.close();
    });

    test('subscribeUser возвращает модель и держит подписку', () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      final olya = bloc.subscribeUser('u2');
      expect(olya?.name, 'Оля');
      expect(repo.incomingSyncIds['u2'], isNotNull);
      await bloc.close();
    });
  });

  group('шторка деталей задачи из списка задач', () {
    testWidgets('выбор исполнителя сохраняет задачу', (tester) async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: TaskListPage(repo, id: 'list-1')),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Иконка деталей в строке задачи открывает шторку.
      await tester.tap(find.byIcon(Icons.tune_outlined));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      // Кандидаты: локальный пользователь + участники домена списка.
      expect(find.text('Купить хлеб'), findsWidgets);
      expect(find.text('Me'), findsOneWidget);
      expect(find.text('Оля'), findsOneWidget);

      await tester.tap(find.text('Оля'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      final saved = repo.item('task-1') as Task;
      expect(saved.executorId, 'u2');
      expect(saved.participantIds, contains('u2'));
    });
  });
}
