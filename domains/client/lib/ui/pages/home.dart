import 'package:flutter/material.dart';
import 'package:kinnee/repository/repository.dart';
import '../ui.dart';



/// «Сводка» — дашборд-точка входа (шаг 32-PR2, дизайн-док §2): шапка
/// (аватар + имя → профиль, ⋮ — меню редких действий), секция «Группы»
/// (строки моих групп, «Все группы», пустое состояние — к знакомствам) и
/// «Списки задач». Баннер блокировки синхронизации живёт в каркасе
/// (AppShell, шаг 32): один экземпляр, виден на любой вкладке — здесь его
/// не дублировать.
///
/// Данных для ленты «что происходит» пока нет (P0-9) — секция появится
/// отдельным шагом; «Сводка» остаётся точкой входа.
///
/// RFC #191, этап 1: раскладка по [LayoutBuilder] ([AdaptiveBreakpoints]).
/// Compact — секции столбцом как на шаге 32-PR2; Medium и Expanded —
/// бенто: секции «Группы»/«Списки задач» сеткой 2 колонки, на Expanded
/// группы внутри панели — плитками сеткой 2 колонки. Материал секций
/// (строки/плитки, ключи-якоря тестов) общий у обеих раскладок.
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

  /// Якорь строки группы в секции «Группы».
  static Key groupKey(String domainId) => Key('dashboardGroup_$domainId');

  const HomePage(
    this.repository,
    {
      super.key,
      this.title,
    }
  );
  final String? title;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    return HomeView(title: title, repository: repository);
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

/// Compact (< 600dp): секции столбцом, как на шаге 32-PR2.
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

/// Medium/Expanded — бенто «Сводки» (RFC #191, этап 1): секции «Группы» и
/// «Списки задач» сеткой 2 колонки (левая тяжелее — 2/3 ширины), на
/// [groupsGrid] группы внутри панели — плитками сеткой 2 колонки.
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
