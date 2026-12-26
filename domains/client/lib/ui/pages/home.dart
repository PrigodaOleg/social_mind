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
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final me = repository.me;
    // Строки моих групп: чтение на сборку («Сводка» — точка входа, не лента,
    // §2 дизайн-дока); обновляется при возврате на вкладку (навигация
    // перерисовывает делегата).
    final domains =
        repository.getModels<Domain>(me.domainsIds).values.toList();
    return Scaffold(
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 24 + MediaQuery.of(context).padding.bottom),
        children: [
          _DashboardHeader(me: me, repository: repository),
          const SizedBox(height: 16),
          Text(
            l.domainListPageName,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(height: 8),
          _SectionBody(
            key: HomePage.groupsSectionKey,
            children: [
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
            ],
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

/// Секция с тонкой рамкой вокруг строк (стиль таймлайна).
class _SectionBody extends StatelessWidget {
  const _SectionBody({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: TimelinePalette.of(Theme.of(context).brightness).card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: TimelinePalette.of(Theme.of(context).brightness).border),
      ),
      child: Column(children: children),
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
