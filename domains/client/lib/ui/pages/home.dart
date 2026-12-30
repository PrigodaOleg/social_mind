import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/state.dart';
import 'package:kinnee/ui/widgets/task_list_tile.dart';
import '../ui.dart';



/// «Сводка» — дашборд-точка входа (шаг 32-PR2, дизайн-док §2): шапка
/// (аватар + имя → профиль, ⋮ — меню редких действий), секция «Группы»
/// (строки моих групп, «Все группы», пустое состояние — к знакомствам) и
/// «Списки задач». Баннер блокировки синхронизации живёт в каркасе
/// (AppShell, шаг 32): один экземпляр, виден на любой вкладке — здесь его
/// не дублировать.
///
/// RFC #191, этап 1: раскладка по [LayoutBuilder] ([AdaptiveBreakpoints]).
/// Compact — секции столбцом как на шаге 32-PR2; Medium и Expanded —
/// бенто: секции сеткой 2 колонки, на Expanded группы внутри панели —
/// плитками сеткой 2 колонки. Материал секций (строки/плитки, ключи-якоря
/// тестов) общий у обеих раскладок.
///
/// RFC #191, этап 2 — KPI-виджеты данных: панель «Что происходит»
/// (Просрочено / Входящие / Необработанные — счётчики с переходами) и
/// панель «Сегодня» (задачи с дедлайном сегодня, тайлы #168). Данные —
/// из [SummaryBloc] (локальный расчёт по dueAt и collectBacklog
/// таймлайна) и [InvitationBloc] (actionable-инбокс #201); своих
/// таймеров нет. Панели одного ряда бенто — одной высоты.
class HomePage extends StatelessWidget {
  static const routeName = '/home';

  // Стабильные якоря тестов (шаг 32-PR2): иконки Доски и серый UUID
  // заменены на Key + семантику из ARB (D6, дизайн-док §2).
  static const headerKey = Key('dashboardHeader');
  static const moreMenuKey = Key('dashboardMoreMenu');
  static const groupsSectionKey = Key('dashboardGroups');
  static const emptyGroupsKey = Key('dashboardEmptyGroups');
  static const allGroupsKey = Key('dashboardAllGroups');
  static const taskListsKey = Key('dashboardTaskLists');

  // KPI-виджеты (этап 2).
  static const kpiSectionKey = Key('dashboardKpi');
  static const kpiOverdueKey = Key('dashboardKpiOverdue');
  static const kpiIncomingKey = Key('dashboardKpiIncoming');
  static const kpiBacklogKey = Key('dashboardKpiBacklog');
  static const todaySectionKey = Key('dashboardToday');
  static const todayEmptyKey = Key('dashboardTodayEmpty');

  /// Якорь строки группы в секции «Группы».
  static Key groupKey(String domainId) => Key('dashboardGroup_$domainId');

  /// Якорь плитки задачи в панели «Сегодня».
  static Key todayTaskKey(String taskId) => Key('dashboardTask_$taskId');

  const HomePage(
    this.repository,
    {
      super.key,
      this.title,
      this.summaryNow,
    }
  );
  final String? title;
  final Repository repository;

  /// Точка «сейчас» для KPI-дедлайнов (паттерн [TaskListTile.now]):
  /// null — DateTime.now(). Инжект для тестов — CI живёт в другой
  /// календарной сутки, чем локальная машина; виджет-тесты прибивают
  /// «сегодня» фиксированным временем.
  final DateTime Function()? summaryNow;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      // KPI-данные «Сводки» (этап 2). «Входящие» считает сам SummaryBloc
      // (сервисный предикат isActionable #201) по событиям транспорта,
      // без периодики: периодический опрос санкционирован только
      // открытому экрану инбокса (его InvitationBloc), session-scoped
      // «Сводка» второго поллера не заводит.
      create: (_) => SummaryBloc(
        repository: repository,
        nowSource: summaryNow,
      )..add(const SummaryStateInitRequested()),
      child: HomeView(title: title, repository: repository),
    );
  }
}

class HomeView extends StatelessWidget {
  const HomeView({
    super.key,
    this.title,
    required this.repository
  });

  final String? title;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final me = repository.me;
    // Строки моих групп: чтение на сборку («Сводка» — точка входа, не лента,
    // §2 дизайн-дока); обновляется при возврате на вкладку (навигация
    // перерисовывает делегата).
    final domains =
        repository.getModels<Domain>(me.domainsIds).values.toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        // Слот считается от ширины ОКНА, как в каркасе (AppShell): иначе в
        // полосе ~1024–1104dp рельс уже показан, а страница, получившая
        // минус ширина рельса, осталась бы в medium — виды разъехались бы.
        // LayoutBuilder оставлен: перерисовка при ресайзе окна.
        final slot =
            AdaptiveBreakpoints.of(MediaQuery.sizeOf(context).width);
        if (slot == AdaptiveSlot.compact) {
          return _CompactDashboard(
              repository: repository, me: me, domains: domains);
        }
        return _BentoDashboard(
          repository: repository,
          me: me,
          domains: domains,
          // Expanded: группы — плитками сеткой 2 колонки.
          groupsGrid: slot == AdaptiveSlot.expanded,
        );
      },
    );
  }
}

/// Максимальная ширина контента бенто: на широком окне секции не
/// растягиваются на весь экран, панель центрируется.
const double _kSummaryMaxContentWidth = 1160;

/// Заголовок секции «Сводки» (общий стиль Compact и бенто).
TextStyle _summarySectionTitle(TimelinePalette palette) => TextStyle(
      color: palette.textSecondary,
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
    );

/// Строки секции «Группы» (общий материал раскладок): мои группы,
/// при пустоте — подсказка к знакомствам, в конце — «Все группы».
List<Widget> _groupRows({
  required AppLocalizations l,
  required NavigatorState n,
  required List<Domain> domains,
}) {
  return [
    if (domains.isEmpty)
      _DashboardTile(
        key: HomePage.emptyGroupsKey,
        icon: Icons.qr_code_2,
        label: l.dashboardEmptyGroups,
        onTap: () => n.pushNamed(InvitationPage.routeName),
      )
    else
      for (final domain in domains)
        _DashboardTile(
          key: HomePage.groupKey(domain.id),
          icon: Icons.group_work,
          label: domain.title,
          onTap: () => n.pushNamed(
            '${DomainContentPage.routeName}/${domain.id}',
            arguments: {'id': domain.id},
          ),
        ),
    _DashboardTile(
      key: HomePage.allGroupsKey,
      icon: Icons.grid_view_outlined,
      label: l.dashboardAllGroups,
      onTap: () => n.pushNamed(DomainListPage.routeName),
    ),
  ];
}

/// Compact (< 600dp): секции столбцом, как на шаге 32-PR2. KPI-панель и
/// «Сегодня» идут первыми — «3-секундное сканирование состояния дел»
/// (RFC #191).
class _CompactDashboard extends StatelessWidget {
  const _CompactDashboard({
    required this.repository,
    required this.me,
    required this.domains,
  });

  final Repository repository;
  final User me;
  final List<Domain> domains;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Scaffold(
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 24 + MediaQuery.of(context).padding.bottom),
        children: [
          _DashboardHeader(me: me, repository: repository),
          const SizedBox(height: 16),
          _KpiPanel(),
          const SizedBox(height: 16),
          _TodayPanel(),
          const SizedBox(height: 16),
          Text(l.domainListPageName, style: _summarySectionTitle(palette)),
          const SizedBox(height: 8),
          _SectionBody(
            key: HomePage.groupsSectionKey,
            children: _groupRows(l: l, n: n, domains: domains),
          ),
          const SizedBox(height: 16),
          _DashboardTile(
            key: HomePage.taskListsKey,
            icon: Icons.task_alt,
            label: l.taskListsPageName,
            onTap: () => n.pushNamed(TaskListsPage.routeName),
          ),
        ],
      ),
    );
  }
}

/// Medium/Expanded — бенто «Сводки» (RFC #191): ряд KPI — панель
/// «Сегодня» (2/3) и «Что происходит» (1/3) одной высоты, ниже ряд
/// «Группы»/«Списки задач» этапа 1 (на [groupsGrid] группы внутри панели —
/// плитками сеткой 2 колонки).
class _BentoDashboard extends StatelessWidget {
  const _BentoDashboard({
    required this.repository,
    required this.me,
    required this.domains,
    required this.groupsGrid,
  });

  final Repository repository;
  final User me;
  final List<Domain> domains;

  /// Expanded: группы — плитками сеткой 2 колонки; Medium — строками.
  final bool groupsGrid;

  /// Плитки групп сеткой 2 колонки (Expanded): материал тот же, что и в
  /// строках, «Все группы» — последней плиткой; пустое состояние (сетке
  /// нечего делить) — одной плиткой на всю ширину панели.
  List<Widget> _groupGrid(AppLocalizations l, NavigatorState n) {
    if (domains.isEmpty) {
      return _groupRows(l: l, n: n, domains: domains);
    }
    return [
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 2.6,
        padding: EdgeInsets.zero,
        children: _groupRows(l: l, n: n, domains: domains),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    return Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints:
              const BoxConstraints(maxWidth: _kSummaryMaxContentWidth),
          child: ListView(
            padding: EdgeInsets.fromLTRB(
                24, 16, 24, 24 + MediaQuery.of(context).padding.bottom),
            children: [
              _DashboardHeader(me: me, repository: repository),
              const SizedBox(height: 16),
              // Панели ряда — одной высоты (IntrinsicHeight + stretch):
              // «Сегодня» и KPI заканчиваются на одной линии.
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 2, child: _TodayPanel()),
                    const SizedBox(width: 16),
                    Expanded(flex: 1, child: _KpiPanel()),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: _SectionBody(
                      key: HomePage.groupsSectionKey,
                      // Заголовок секции — внутри панели: обе панели бенто
                      // стартуют с одной высоты (правая панель заголовка
                      // не имеет, её ярлык — строка-плитка внутри).
                      header: l.domainListPageName,
                      children: groupsGrid
                          ? _groupGrid(l, n)
                          : _groupRows(l: l, n: n, domains: domains),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 1,
                    child: _SectionBody(
                      children: [
                        _DashboardTile(
                          key: HomePage.taskListsKey,
                          icon: Icons.task_alt,
                          label: l.taskListsPageName,
                          onTap: () => n.pushNamed(TaskListsPage.routeName),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Панель «Сегодня» (этап 2): задачи с дедлайном сегодня — тайлы #168
/// ([TaskListTile]); тап по задаче — страница её списка задач. Пустое
/// состояние — данные («На сегодня всё чисто»), не заглушка.
class _TodayPanel extends StatelessWidget {
  const _TodayPanel();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    final summary = context.read<SummaryBloc>();
    return BlocBuilder<SummaryBloc, SummaryState>(
      builder: (context, state) {
        return _SectionBody(
          key: HomePage.todaySectionKey,
          header: state.today.isEmpty
              ? l.dashboardTodayTitle
              : '${l.dashboardTodayTitle} · ${state.today.length}',
          children: [
            if (state.today.isEmpty)
              _TodayEmptyRow(
                key: HomePage.todayEmptyKey,
                label: l.dashboardTodayEmpty,
              )
            else
              for (final entry in state.today)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _SummaryTaskTile(
                    key: HomePage.todayTaskKey(entry.task.id),
                    entry: entry,
                    executorLabel: _executorLabel(summary, l, entry),
                    onOpenList: () {
                      // Тап по названию фокусирует поле и открывает
                      // клавиатуру — гасим фокус до перехода, иначе при
                      // возврате на «Сводку» клавиатура останется.
                      FocusManager.instance.primaryFocus?.unfocus();
                      n.pushNamed('${TaskListPage.routeName}/${entry.listId}');
                    },
                    onComplete: (value) => summary.add(
                        SummaryTaskCompletionRequested(entry.task, value)),
                  ),
                ),
          ],
        );
      },
    );
  }

  /// Подпись исполнителя на плитке «Сводки» — зеркало _executorLabel
  /// списка задач: «Вы»/имя из профиля участника/плейсхолдер, пока
  /// профиль не приехал (форматит UI, bloc отдаёт только имя).
  String _executorLabel(
      SummaryBloc bloc, AppLocalizations l, SummaryTaskEntry entry) {
    final executorId = entry.task.executorId;
    if (executorId.isEmpty) return '';
    if (executorId == bloc.selfUserId) return l.taskTileYou;
    final name = bloc.userName(executorId, entry.domainId);
    return name.isNotEmpty ? name : l.taskDetailsExecutor;
  }
}

/// Плитка задачи «Сегодня»: переиспользованный тайл с дедлайном и
/// исполнителем (#168) в материале списка задач (Material + рамка).
/// Тап мимо поля ввода и по названию — переход к списку задачи; чекбокс —
/// завершение прямо с «Сводки» (та же семантика, что в списке).
class _SummaryTaskTile extends StatelessWidget {
  const _SummaryTaskTile({
    super.key,
    required this.entry,
    required this.executorLabel,
    required this.onOpenList,
    required this.onComplete,
  });

  final SummaryTaskEntry entry;
  final String executorLabel;
  final VoidCallback onOpenList;
  final ValueChanged<bool> onComplete;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final l = AppLocalizations.of(context);
    return Material(
      color: palette.card,
      // Клип обязателен: внутренний colorField тайла квадратный и без
      // клипа вылезает за скруглённые углы (см. список задач).
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: palette.border),
      ),
      child: InkWell(
        onTap: onOpenList,
        child: TaskListTile(
          title: entry.task.title,
          value: entry.task.isCompleted,
          executorName: executorLabel,
          dueAt: entry.task.dueAt,
          dueLabel: entry.task.dueAt == null
              ? null
              : taskDueLabel(entry.task.dueAt!, l.localeName),
          backgroundColor: palette.card,
          onValueChanged: onComplete,
          onTitleTap: onOpenList,
        ),
      ),
    );
  }
}

/// Пустая «Сегодня»-строка — данные, а не заглушка: спокойное «На сегодня
/// всё чисто» с иконкой. Некликабельна: действия «создать задачу» живут в
/// списках задач.
class _TodayEmptyRow extends StatelessWidget {
  const _TodayEmptyRow({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: palette.chipBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.border),
              ),
              child: const Icon(Icons.wb_sunny_outlined,
                  size: 20, color: TimelinePalette.statusAwake),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// KPI-панель «Что происходит» (этап 2): счётчики с переходами, все из
/// [SummaryBloc].
/// - «Просрочено» — локальный расчёт по dueAt; тап ведёт к списку задач:
///   одной группе — сразу в его список, в нескольких — на обзор «Списки
///   задач». Ноль — без перехода (некуда).
/// - «Входящие» — actionable-приглашения (фильтр сервиса isActionable,
///   #201), перечитка по событиям транспорта, без периодики; тап — инбокс
///   (он же место отправки приглашений, поэтому жив и при нуле).
/// - «Необработанные» — бэклог таймлайна ([SummaryState.backlogCount] из
///   collectBacklog); тап — «Расписание», там бэклог и «Вставить в окно».
class _KpiPanel extends StatelessWidget {
  const _KpiPanel();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    return BlocBuilder<SummaryBloc, SummaryState>(
      builder: (context, summary) {
        final overdue = summary.overdue;
        return _SectionBody(
          key: HomePage.kpiSectionKey,
          header: l.dashboardKpiTitle,
          children: [
            _KpiTile(
              key: HomePage.kpiOverdueKey,
              icon: Icons.error_outline,
              label: l.dashboardOverdueTitle,
              count: overdue.length,
              destructive: overdue.isNotEmpty,
              onTap: overdue.isEmpty
                  ? null
                  : () => n.pushNamed(_overdueRoute(overdue)),
            ),
            const SizedBox(height: 4),
            _KpiTile(
              key: HomePage.kpiIncomingKey,
              icon: Icons.inbox_outlined,
              label: l.dashboardIncomingTitle,
              count: summary.incomingCount,
              onTap: () => n.pushNamed(InvitationPage.routeName),
            ),
            const SizedBox(height: 4),
            _KpiTile(
              key: HomePage.kpiBacklogKey,
              icon: Icons.inventory_2_outlined,
              label: l.dashboardBacklogTitle,
              count: summary.backlogCount,
              onTap: () => n.pushNamed(LifeTimelinePage.routeName),
            ),
          ],
        );
      },
    );
  }

  /// Куда ведёт «Просрочено»: вся просрочка в одном списке — сразу в него,
  /// в нескольких — обзор списков задач.
  String _overdueRoute(List<SummaryTaskEntry> overdue) {
    final listId = overdue.first.listId;
    final singleList = overdue.every((entry) => entry.listId == listId);
    return singleList
        ? '${TaskListPage.routeName}/$listId'
        : TaskListsPage.routeName;
  }
}

/// Счётчик-KPI «Сводки»: иконка в чипе, подпись, число (табличные
/// цифры), шеврон — только при живом переходе. Просрочка > 0 тонируется
/// статусным кораллом таймлайна.
class _KpiTile extends StatelessWidget {
  const _KpiTile({
    super.key,
    required this.icon,
    required this.label,
    required this.count,
    this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final int count;
  final VoidCallback? onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final tone = destructive ? TimelinePalette.statusFatigue : palette.textPrimary;
    return Semantics(
      button: onTap != null,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: palette.chipBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.border),
                ),
                child: Icon(icon, size: 20, color: tone),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tone,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '$count',
                style: TextStyle(
                  color: tone,
                  fontSize: 16,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right,
                  size: 20,
                  color: palette.textSecondary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Шапка «Сводки» (§2): аватар + имя — вход в профиль (D6: серый UUID
/// с главного экрана убран, ID виден на странице профиля), ⋮ — меню
/// настройки и редких действий (реш. №3, №5).
class _DashboardHeader extends StatelessWidget {
  const _DashboardHeader({required this.me, required this.repository});

  final User me;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final avatarBytes = me.avatarId.isNotEmpty
        ? repository.getImage(me.avatarId)
        : null;
    // Пустое имя (Blank user — dev-сценарий): слово страницы из ARB, не
    // название destination — шапка по §2 это «аватар + имя» (замечание
    // фермы к сборке 5a9a640).
    final name = me.name.trim().isNotEmpty ? me.name : l.navTabDashboard;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            key: HomePage.headerKey,
            borderRadius: BorderRadius.circular(14),
            onTap: () => n.pushNamed(UserProfilePage.routeName),
            child: Semantics(
              button: true,
              label: l.userProfilePageName,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: palette.chipBg,
                      foregroundColor: palette.textSecondary,
                      backgroundImage: avatarBytes != null
                          ? MemoryImage(avatarBytes)
                          : null,
                      child: avatarBytes == null
                          ? const Icon(Icons.person, size: 20)
                          : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        PopupMenuButton<String>(
          key: HomePage.moreMenuKey,
          tooltip: l.dashboardMoreMenu,
          icon: Icon(Icons.more_vert, color: palette.textSecondary),
          onSelected: (routeName) => n.pushNamed(routeName),
          itemBuilder: (_) => [
            PopupMenuItem(
              value: ContactListPage.routeName,
              child: _MenuRow(
                  icon: Icons.contacts, label: l.contactListPageName),
            ),
            PopupMenuItem(
              value: InvitationPage.routeName,
              child: _MenuRow(
                  icon: Icons.person_add_alt, label: l.invitationsPageTitle),
            ),
            PopupMenuItem(
              value: NotificationsPage.routeName,
              child: _MenuRow(
                  icon: Icons.notifications_none,
                  label: l.menuNotificationRules),
            ),
            PopupMenuItem(
              value: UserProfilePage.routeName,
              child: _MenuRow(
                  icon: Icons.person_outline, label: l.userProfilePageName),
            ),
            // Шаг 43: настройки приложения (тема, язык, хранилища, о приложении).
            PopupMenuItem(
              value: SettingsPage.routeName,
              child: _MenuRow(
                  icon: Icons.settings_outlined, label: l.settingsPageName),
            ),
          ],
        ),
      ],
    );
  }
}

/// Строка меню ⋮: иконка + подпись из ARB.
class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Row(
      children: [
        Icon(icon, size: 20, color: palette.textSecondary),
        const SizedBox(width: 10),
        // Expanded: подпись не ломает пункт меню на крупном шрифте —
        // ужимается с многоточием вместо RenderFlex overflow.
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Секция с тонкой рамкой вокруг строк (стиль таймлайна); [header] —
/// заголовок внутри панели (бенто «Сводки»: панели ряда стартуют с одной
/// высоты, поэтому заголовок секции живёт в панели, а не над ней).
class _SectionBody extends StatelessWidget {
  const _SectionBody({super.key, this.header, required this.children});

  final String? header;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.only(left: 8, top: 4, bottom: 6),
              child: Text(
                header!,
                style: _summarySectionTitle(palette),
              ),
            ),
          ...children,
        ],
      ),
    );
  }
}

/// Строка «Сводки» в стиле таймлайна: иконка в чипе, подпись, шеврон.
/// Никаких теней и сиреневой тонировки Material.
class _DashboardTile extends StatelessWidget {
  const _DashboardTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final tone = destructive ? TimelinePalette.error : palette.textPrimary;
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: palette.chipBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.border),
                ),
                child: Icon(icon, size: 20, color: tone),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tone,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: palette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
