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
  // Чужая User-модель приватна (экспонирование): в домене лежит её
  // маскированная копия - профиль участника (id + имя), из него пикер
  // исполнителя берёт карточку.
  final olyaProfile = MemberProfile(
    id: Exposition.profileId('u2', domain.id),
    userId: olya.id,
    name: olya.name,
  )..parents[domain.id] = 'Domain';
  domain.children[olyaProfile.id] = olyaProfile.type;
  return [me, domain, list, task, olyaProfile];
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

    test('переназначение убирает прежнего исполнителя из участников; «Никто» — обе записи',
        () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      Future<void> assign(String executorId) async {
        bloc.add(TaskDetailsSaved(
          task: bloc.state.tasks['task-1']!,
          executorId: executorId,
        ));
        await bloc.stream
            .firstWhere((s) => s.tasks['task-1']?.executorId == executorId);
      }

      // Прежде новый исполнитель добавлялся к прежнему: в проде задача
      // «математика» с одним исполнителем несла в участниках и создателя.
      await assign('u2');
      await assign('me');
      var saved = repo.item('task-1') as Task;
      expect(saved.participantIds, ['me'],
          reason: 'исполнитель один — участник один');

      await assign('');
      saved = repo.item('task-1') as Task;
      expect(saved.executorId, '');
      expect(saved.participantIds, isEmpty,
          reason: '«Никто» снимает и исполнителя, и его запись в участниках');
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
    test('init подписывает профили участников домена на синк', () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      // Пикер исполнителя строится из локального кэша. Без подписки
      // (subscribeToSync при subscriberId == null молча не подписывается)
      // профиль участника никогда не скачивается - пикер показывает только
      // «Я». Чужая User-модель приватна и не подписывается вовсе.
      final profileId = Exposition.profileId('u2', 'domain-1');
      expect(repo.incomingSyncIds[profileId], isNotNull);
      expect(repo.incomingSyncIds['u2'], isNull);
      await bloc.close();
    });

    test('subscribeUser возвращает карточку из профиля и держит подписку',
        () async {
      final repo = FakeRepository.withModels(buildGraph('me'), 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      final olya = bloc.subscribeUser('u2');
      expect(olya?.id, 'u2');
      expect(olya?.name, 'Оля');
      expect(repo.incomingSyncIds[Exposition.profileId('u2', 'domain-1')], isNotNull);
      await bloc.close();
    });

    test('в личном списке под пользователем кандидатов, кроме себя, нет',
        () async {
      final models = buildGraph('me');
      final personal = TaskList(id: 'personal-list', title: 'Личное')
        ..parents['me'] = 'User';
      final repo = FakeRepository.withModels([...models, personal], 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'personal-list')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      expect(bloc.userName('u2'), ''); // профиль не из этого домена
      expect(bloc.userName('me'), 'Дима');
      await bloc.close();
    });
  });

  group('TaskListBloc: TaskCompletionRequested', () {
    test('задача без названия завершается (молчаливый guard, ферма A4)', () async {
      final models = buildGraph('me');
      final nameless = Task(id: 'task-2', title: '', originatorId: 'me');
      (models[2] as TaskList).addTask(nameless);
      // Задача лежит в хранилище отдельно от списка (addTask только
      // линкует: tasks map + parents) - сеем её как самостоятельную модель.
      models.add(nameless);
      final repo = FakeRepository.withModels(models, 'me');
      final bloc = TaskListBloc(repository: repo, parentId: 'list-1')
        ..add(const TaskListStateInitRequested());
      await bloc.stream.firstWhere((s) => s.list != null);

      final task = bloc.state.tasks['task-2']!;
      expect(task.title, isEmpty);
      // До фикса молчаливый guard по пустому title делал тап no-op.
      bloc.add(TaskCompletionRequested(task: task, isComplited: true));
      await bloc.stream.firstWhere((s) => s.tasks['task-2']?.isCompleted == true);

      final saved = repo.item('task-2') as Task;
      expect(saved.isCompleted, isTrue);
      expect(saved.completedAt, isNotNull);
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
