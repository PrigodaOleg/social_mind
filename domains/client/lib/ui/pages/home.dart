import 'package:flutter/material.dart';
import 'package:kinnee/repository/repository.dart';
import '../ui.dart';



/// Домашний экран. Следит за блокировкой синхронизации репозитория: когда
/// правки не уходят в облако из-за отсутствия аккаунта, показывает
/// MaterialBanner. Репозиторий сообщает о блокировке один раз при переходе и
/// снимает её после подтверждённого сервером цикла; закрытый пользователем
/// баннер возвращается только со следующей блокировкой. Ничего не ждёт от
/// сети: это чистый подписчик репозитория (local-first).
class HomePage extends StatefulWidget {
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
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final int _syncBlockedSubscription;

  // Баннер закрыт пользователем до конца текущей блокировки.
  bool _syncBannerDismissed = false;

  @override
  void initState() {
    super.initState();
    _syncBlockedSubscription = widget.repository.addSyncBlockedListener(
      _onSyncBlocked,
    );
  }

  @override
  void dispose() {
    widget.repository.removeSyncBlockedListener(_syncBlockedSubscription);
    super.dispose();
  }

  void _onSyncBlocked(String? code) {
    if (!mounted) return;
    // Баннер живёт в мессенджере приложения и переживёт эту страницу, поэтому
    // мессенджер запоминаем здесь: искать его по context после размонтажа
    // нельзя. Баннеры приложения - только наши, так что «текущий» баннер
    // мессенджера всегда наш.
    final messenger = ScaffoldMessenger.of(context);
    if (code == null) {
      // Блокировка снята: баннер уходит, следующая блокировка покажет новый.
      _syncBannerDismissed = false;
      messenger.hideCurrentMaterialBanner();
      return;
    }
    // Тексты есть только для блокировки аккаунта - другие коды репозиторий
    // пока не сообщает.
    if (code != 'not-authenticated') return;
    if (_syncBannerDismissed) return;
    final l = AppLocalizations.of(context);
    // В стеке навигации могут жить несколько страниц дома (выход и вход
    // подменяют только страницу логина), а слушатель у них общий: показываем
    // один баннер, а не по одному с каждой страницы.
    messenger.clearMaterialBanners();
    messenger.showMaterialBanner(
      MaterialBanner(
        leading: Icon(Icons.cloud_off, color: Theme.of(context).colorScheme.error),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l.syncBlockedAuthTitle,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(l.syncBlockedAuthBody),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              _syncBannerDismissed = true;
              messenger.hideCurrentMaterialBanner();
            },
            child: Text(l.syncBlockedDismiss),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return HomeView(title: widget.title, repository: widget.repository);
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
            icon: Icons.task_alt,
            label: l.taskListsPageName,
            onTap: () => n.pushNamed(TaskListsPage.routeName),
          ),
          _BoardTile(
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
            icon: Icons.exit_to_app,
            label: l.boardExit,
            destructive: true,
            onTap: () {
              repository.myId = null;
              // Замена всего стека на Login: без removeUntil в стеке копятся
              // дубли Home после «выйти → войти», и кнопка «назад» возвращает
              // в Home вышедшего пользователя.
              n.pushNamedAndRemoveUntil(LoginPage.routeName, (route) => false);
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
