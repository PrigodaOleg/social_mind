// Личный день и доменная задача в проде-форме графа: домен у пользователя
// лежит в domainsIds (User.link(to: Domain)), а НЕ в children; список — в
// children домена, задачи — в карте TaskList.tasks. Своя задача (исполнитель
// — я) обязана стоять на личном таймлайне (user-scenario #190: на устройстве
// личный день показывал «Свободно 24 ч» при корректном графе).
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/timeline/life_timeline_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../testing/memory_local_storage.dart';

const _domainId = 'dom-1';
const _partner = 'partner';

List<Model> _productionGraph(String meId, DateTime today) {
  DateTime at(int hour) => DateTime(today.year, today.month, today.day, hour);
  final me = User(id: meId, name: 'A');
  // Как делает продукт (User.link(to: Domain)): только domainsIds.
  me.domainsIds.add(_domainId);
  final domain = Domain(
    id: _domainId,
    title: 'Знакомство',
    originatorId: meId,
    participantsIds: [meId, _partner],
  );
  domain.parents[meId] = 'User';
  final profile = MemberProfile(
    id: Exposition.profileId(_partner, _domainId),
    userId: _partner,
    name: 'B',
  )..parents[_domainId] = 'Domain';
  domain.children[profile.id] = 'MemberProfile';
  final list = TaskList(id: 'list-1', title: 'Дела');
  list.parents[_domainId] = 'Domain';
  domain.children['list-1'] = 'TaskList';
  final own = Task(
    id: 'task-own',
    title: 'Своя задача',
    originatorId: meId,
    executorId: meId,
    timeRange: TimeRange(start: at(10), end: at(11)),
    participantIds: [meId],
  );
  final other = Task(
    id: 'task-other',
    title: 'Чужая задача',
    originatorId: meId,
    executorId: _partner,
    timeRange: TimeRange(start: at(14), end: at(15)),
    participantIds: [_partner],
  );
  // UI-создание (TaskList.addTask): tasks + task.parents, без children.
  for (final task in [own, other]) {
    list.tasks[task.id] = task.type;
    task.parents['list-1'] = 'TaskList';
  }
  return [me, domain, profile, list, own, other];
}

class _FakeRepository extends Repository {
  _FakeRepository(MemoryLocalStorage store, User meUser)
      : super(localStorage: store, remoteStorages: const {}) {
    me = store.getItem(id: meUser.id) as User? ?? meUser;
  }
}

List<String> _pageTexts(WidgetTester tester) {
  final viewportW =
      tester.view.physicalSize.width / tester.view.devicePixelRatio;
  return tester
      .elementList(find.byType(Text))
      .where((el) {
        final box = el.renderObject;
        if (box is! RenderBox || !box.hasSize) return false;
        final left = box.localToGlobal(Offset.zero).dx;
        return left > -0.5 && left < viewportW - 0.5;
      })
      .map((el) => (el.widget as Text).data ?? '')
      .where((t) => t.isNotEmpty)
      .toList();
}

void main() {
  test('резолвер личного дня: своя задача домена из domainsIds собирается', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final graph = {for (final m in _productionGraph('me', today)) m.id: m};
    T? get<T extends Model>(String id) =>
        graph[id] is T ? graph[id] as T : null;
    final resolved = GraphResolver(get).resolve(
      mode: TimelineMode.personalFocus,
      focusUserId: 'me',
      window: TimeRange(
        start: DateTime(today.year, today.month, today.day - 1, 20),
        end: DateTime(today.year, today.month, today.day + 1, 4),
      ),
    );
    final ids = resolved.schedulables.map((r) => r.model.id).toList();
    expect(ids, contains('task-own'),
        reason: 'своя задача домена — на личном дне; собрано: $ids');
    expect(ids, isNot(contains('task-other')),
        reason: 'чужая задача личный день не занимает');
  });

  testWidgets('экран: личная страница показывает свою задачу домена', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    // Ошибки рендера не глушим: переполнения и прочее падают тест, а не
    // проходят незамеченными (как в life_timeline_screen_test).
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final store = MemoryLocalStorage()..seed(_productionGraph('me', today));
    final repo = _FakeRepository(store, User(id: 'me', name: 'A'));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SafeArea(child: LifeTimelineView(repository: repo)),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull,
        reason: 'экран личной страницы брошен без ошибок рендера');
    final texts = _pageTexts(tester);
    expect(texts, contains('Своя задача'),
        reason: 'личная страница рисует свою доменную задачу; тексты: $texts');
    expect(texts, isNot(contains('Чужая задача')));
  });
}
