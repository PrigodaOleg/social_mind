import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/task_list.dart';
import 'package:kinnee/ui/theme/app_theme.dart';
import 'package:kinnee/ui/widgets/task_list_tile.dart';

import 'testing/memory_local_storage.dart';

/// Шаг 33 (P1-6/P1-8/P1-1 тайл-часть): дедлайн на тайле с подсветкой
/// просрочки, явная точка входа «Назначить», исполнитель на тайле.
void main() {
  // Кириллические подписи в квадратном тестовом шрифте переполняют тайл
  // на ширине телефона (грабли AGENTS): ширина 800 + textScale 0.75.
  void widen(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
  }

  group('TaskListTile: дедлайн и просрочка (fixed clock)', () {
    final now = DateTime(2026, 12, 24, 12);
    final past = DateTime(2026, 12, 20);
    final future = DateTime(2027, 1, 5);

    Widget tile({
      bool value = false,
      DateTime? dueAt,
    }) =>
        MaterialApp(
          home: Scaffold(
            body: TaskListTile(
              title: 'Задача',
              value: value,
              onValueChanged: (_) {},
              dueAt: dueAt,
              dueLabel: dueAt == null ? null : '20 дек',
              now: now,
            ),
          ),
        );

    testWidgets('просрочка подсвечена: рамка и метка статусным кораллом',
        (tester) async {
      widen(tester);
      await tester.pumpWidget(tile(dueAt: past));

      final w = tester.widget<TaskListTile>(find.byType(TaskListTile));
      expect(w.isOverdue, isTrue);

      // Метка дедлайна окрашена статусным кораллом (семантика просрочки
      // таймлайна - TimelinePalette.statusFatigue).
      expect(
        tester.widget<Text>(find.text('20 дек')).style?.color,
        TimelinePalette.statusFatigue,
      );
      // Рамка просрочки поверх тайла.
      expect(
        find.byWidgetPredicate((widget) =>
            widget is Container && widget.foregroundDecoration != null),
        findsOneWidget,
      );
    });

    testWidgets('завершённая задача без подсветки', (tester) async {
      widen(tester);
      await tester.pumpWidget(tile(dueAt: past, value: true));

      final w = tester.widget<TaskListTile>(find.byType(TaskListTile));
      expect(w.isOverdue, isFalse);
      expect(
        tester.widget<Text>(find.text('20 дек')).style?.color,
        isNot(TimelinePalette.statusFatigue),
      );
      expect(
        find.byWidgetPredicate((widget) =>
            widget is Container && widget.foregroundDecoration != null),
        findsNothing,
      );
    });

    testWidgets('дедлайн в будущем не подсвечивается', (tester) async {
      widen(tester);
      await tester.pumpWidget(tile(dueAt: future));

      expect(
        tester.widget<TaskListTile>(find.byType(TaskListTile)).isOverdue,
        isFalse,
      );
      expect(
        find.byWidgetPredicate((widget) =>
            widget is Container && widget.foregroundDecoration != null),
        findsNothing,
      );
    });

    testWidgets('без дедлайна метки нет', (tester) async {
      widen(tester);
      await tester.pumpWidget(tile());

      expect(find.byIcon(Icons.schedule), findsNothing);
      expect(
        tester.widget<TaskListTile>(find.byType(TaskListTile)).isOverdue,
        isFalse,
      );
    });
  });

  group('taskDueLabel: компактный формат', () {
    test('полночь - только дата', () {
      expect(taskDueLabel(DateTime(2026, 2, 5), 'en'), '5 Feb');
    });

    test('с временем - дата и HH:mm', () {
      expect(taskDueLabel(DateTime(2026, 2, 5, 14), 'en'), '5 Feb · 14:00');
      expect(taskDueLabel(DateTime(2026, 2, 5, 0, 30), 'en'), '5 Feb · 00:30');
    });
  });

  group('исполнитель на тайле списка', () {
    /// Граф: домен со списком и задачей; профиль Оли - по флагу (чужая
    /// User-модель приватна, имя исполнителя приходит из маскированной
    /// копии профиля в домене). Билдер - buildGraphModels внизу файла.

    Future<Repository> pumpList(WidgetTester tester, List<Model> models) async {
      final store = MemoryLocalStorage()..seed(models);
      final repo = Repository(localStorage: store, remoteStorages: const {});
      repo.me = store.getItem(id: 'me') as User? ?? User(id: 'me', name: 'Я');
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: TaskListPage(repo, id: 'list-1')),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      return repo;
    }

    testWidgets('имя из профиля участника', (tester) async {
      await pumpList(tester, buildGraphModels(executorId: 'u2'));
      expect(find.text('Оля'), findsOneWidget);
    });

    testWidgets('профиль не приехал - плейсхолдер «Исполнитель»',
        (tester) async {
      await pumpList(tester, buildGraphModels(executorId: 'u2', seedOlyaProfile: false));
      expect(find.text('Assignee'), findsOneWidget);
    });

    testWidgets('свой исполнитель подписывается «You»', (tester) async {
      await pumpList(tester, buildGraphModels(executorId: 'me'));
      expect(find.text('You'), findsOneWidget);
    });

    testWidgets('«Назначить» с тайла открывает пикер и сохраняет исполнителя',
        (tester) async {
      final models = buildGraphModels();
      final store = MemoryLocalStorage()..seed(models);
      final repo = Repository(localStorage: store, remoteStorages: const {});
      repo.me = store.getItem(id: 'me') as User? ?? User(id: 'me', name: 'Я');
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: TaskListPage(repo, id: 'list-1')),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Явная точка входа (person-add) открывает существующую шторку
      // деталей с пикером исполнителя.
      await tester.tap(find.byIcon(Icons.person_add_outlined));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Me'), findsOneWidget);
      expect(find.text('Оля'), findsOneWidget);

      await tester.tap(find.text('Оля'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      final saved = store.getItem(id: 'task-1') as Task;
      expect(saved.executorId, 'u2');
      // Имя исполнителя обновилось на тайле.
      expect(find.text('Оля'), findsOneWidget);
    });
  });
}

/// Граф домена со списком и задачей (копия каркаса task_list_test.dart
/// с параметрами исполнителя и профиля). me = 'me', партнёр = 'u2'.
List<Model> buildGraphModels(
    {String executorId = '', bool seedOlyaProfile = true}) {
  final me = User(id: 'me', name: 'Дима');
  final domain = Domain(
    id: 'domain-1',
    title: 'Дом',
    originatorId: 'me',
    participantsIds: ['me', 'u2'],
  );
  domain.parents['me'] = 'User';
  me.children['domain-1'] = 'Domain';
  final list = TaskList(id: 'list-1', title: 'Дела');
  list.parents['domain-1'] = 'Domain';
  domain.children['list-1'] = 'TaskList';
  final task = Task(id: 'task-1', title: 'Купить хлеб', originatorId: 'me',
      executorId: executorId);
  list.addTask(task);
  final olyaProfile = MemberProfile(
    id: Exposition.profileId('u2', domain.id),
    userId: 'u2',
    name: 'Оля',
  )..parents[domain.id] = 'Domain';
  if (seedOlyaProfile) {
    domain.children[olyaProfile.id] = olyaProfile.type;
    return [me, domain, list, task, olyaProfile];
  }
  return [me, domain, list, task];
}
