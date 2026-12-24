import 'package:flutter/material.dart';
import 'package:kinnee/repository/repository.dart';
import '../navigation.dart';
import '../ui.dart';



/// Домашний экран («Сводка», вкладка каркаса). В PR1 показывает текущую
/// Доску как временное содержимое (секции «Сводки» - следующий PR).
/// Баннер блокировки синхронизации переехал в каркас (AppShell, шаг 32):
/// один экземпляр, виден на любой вкладке.
class HomePage extends StatelessWidget {
  // Страница, на которой просто в виде списка показаны все виды доступных пользователю моделей.
  // Знакомые, друзья, домены, списки задач, проекты, мысли, подходы, статусы, ...
  static const routeName = '/home';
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
    return Scaffold(
      appBar: AppBar(
        title: Text(title ?? l.homePageName),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 8, 16, 24 + MediaQuery.of(context).padding.bottom),
        children: [
          // id текущего пользователя — смирная подпись над карточками
          // (smoke-тесты навигации находят его точным текстом).
          Text(
            repository.me.id,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 12),
          _BoardTile(
            key: UiKeys.homeTaskListsTile,
            icon: Icons.task_alt,
            label: l.taskListsPageName,
            onTap: () => n.pushNamed(TaskListsPage.routeName),
          ),
          _BoardTile(
            key: UiKeys.homeDomainsTile,
            icon: Icons.group_work,
            label: l.domainListPageName,
            onTap: () => n.pushNamed(DomainListPage.routeName),
          ),
          _BoardTile(
            icon: Icons.contacts,
            label: l.contactListPageName,
            onTap: () => n.pushNamed(ContactListPage.routeName),
          ),
          _BoardTile(
            icon: Icons.timeline,
            label: l.lifeTimelineTitle,
            onTap: () => n.pushNamed(LifeTimelinePage.routeName),
          ),
          _BoardTile(
            icon: Icons.person_outline,
            label: l.userProfilePageName,
            onTap: () => n.pushNamed(UserProfilePage.routeName),
          ),
          _BoardTile(
            key: UiKeys.homeInvitationsTile,
            icon: Icons.person_add_alt,
            label: l.invitationsPageTitle,
            onTap: () => n.pushNamed(InvitationPage.routeName),
          ),
          _BoardTile(
            icon: Icons.notifications_none,
            label: l.notificationsPageTitle,
            onTap: () => n.pushNamed(NotificationsPage.routeName),
          ),
          const SizedBox(height: 8),
          _BoardTile(
            key: UiKeys.homeLogoutTile,
            icon: Icons.exit_to_app,
            label: l.boardExit,
            destructive: true,
            onTap: () {
              final nav = Navigator.of(context);
              // Выход через делегат (шаг 32): корень [login], история стёрта
              // (D3) - без removeUntil копились дубли Home после
              // «выйти → войти». Вне каркаса (изолированные тесты) - прежний
              // путь.
              if (nav is AppNavigatorState) {
                nav.logout();
              } else {
                repository.myId = null;
                nav.pushNamedAndRemoveUntil(LoginPage.routeName, (route) => false);
              }
            },
          ),
        ],
      ),
    );
  }
}

/// Строка доски в стиле таймлайна: карточка с тонкой рамкой, иконка в
/// чипе, подпись, шеврон. Никаких теней и сиреневой тонировки Material.
class _BoardTile extends StatelessWidget {
  const _BoardTile({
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: palette.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                    maxLines: 1,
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
      ),
    );
  }
}
