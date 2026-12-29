import 'package:flutter/material.dart';
import 'package:kinnee/repository/repository.dart';

import 'adaptive.dart';
import 'keys.dart';
import 'l10n/app_localizations.dart';
import 'theme/app_theme.dart';

/// Каркас приложения (шаг 32): Scaffold с нижним баром вкладок, над которым
/// живёт единственный навигатор (история переходов). Здесь же - баннер
/// блокировки синхронизации: один экземпляр в каркасе, виден на любой
/// вкладке (переехал из HomePage).
///
/// Бар строится поверх дока таймлайна, не объединяясь с ним: Scaffold
/// снимает с body нижний отступ (SafeArea(top: false) дока пуст, системный
/// отступ забирает бар) - на «Расписании» док + бар суммарно 148dp
/// (§3.6 дизайн-дока шага 32, правила пилюль П1–П19 не затрагиваются).
///
/// RFC #191, этап 1: точки раскладки по [LayoutBuilder] ([AdaptiveBreakpoints]).
/// Compact и Medium - нижний бар как на шаге 32; Expanded (десктоп,
/// > 1024dp) - [NavTabRail] над тем же реестром [NavTabs], нижний бар
/// не рисуется. Логин/сплэш (selectedTabId == null) - барьер и для бара,
/// и для рельса.

/// Слот реестра вкладок: упорядоченный список (id, путь-корень, иконка);
/// подпись - из ARB, родные слова каждого языка ([NavTabs.label]).
class NavTab {
  const NavTab(this.id, this.rootPath, this.icon, {this.visible = true});

  /// Идентификатор слота - он же метка `tab` в [NavStackEntry].
  final String id;

  /// Корневой путь вкладки.
  final String rootPath;

  final IconData icon;

  /// Скрытые слоты появляются вместе со своими фичами: это места реестра,
  /// а не заглушки в баре.
  final bool visible;
}

/// Реестр вкладок. Зарезервированы: `search` (RFC #127), `state` (RFC #137),
/// `graph` (RFC #138, #144), `context` (разбор контекста); `capture`
/// («Записать мысль») - кнопка-действие шага 16, до него скрыта (D1).
class NavTabs {
  NavTabs._();

  /// Кнопка-действие в центре бара; до шага 16 скрыта.
  static const capture =
      NavTab('capture', '/capture', Icons.edit_note, visible: false);

  static const all = <NavTab>[
    NavTab('timeline', '/life-timeline', Icons.schedule),
    capture, // центр - место кнопки-действия (D1)
    NavTab('dashboard', '/home', Icons.dashboard_outlined),
    NavTab('search', '/search', Icons.search, visible: false),
    NavTab('state', '/state', Icons.favorite_outline, visible: false),
    NavTab('graph', '/graph', Icons.account_tree_outlined, visible: false),
    NavTab('context', '/context', Icons.psychology_outlined, visible: false),
  ];

  /// Лимит назначений: при большем числе видимых вкладок первые показываются
  /// в баре, остальные - под «Ещё».
  static const int maxAssigned = 5;

  /// Видимые вкладки в порядке реестра.
  static List<NavTab> get visible => all.where((t) => t.visible).toList();

  static NavTab? byId(String id) {
    for (final t in all) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Вкладка корневого пути записи истории (для записей без метки `tab` -
  /// старый формат стека): метку имеет только корень видимой вкладки.
  static String? idOfPath(String path) {
    for (final t in all) {
      if (t.visible && t.rootPath == path) return t.id;
    }
    return null;
  }

  /// Подпись слота (родные слова, без американизмов); id в коде английские.
  static String label(AppLocalizations l, NavTab tab) {
    switch (tab.id) {
      case 'timeline':
        return l.navTabTimeline;
      case 'dashboard':
        return l.navTabDashboard;
      default:
        // Скрытые слоты в баре не рисуются; подписи появят их шаги.
        return tab.id;
    }
  }
}

/// Нижний бар каркаса: вкладки слева и справа, центр - слот кнопки-действия
/// (скрыт до шага 16, D1). Компактный, ≈52dp + SafeArea (D4), палитра
/// приложения в духе дока таймлайна (_DockTab).
class NavTabBar extends StatelessWidget {
  const NavTabBar({
    super.key,
    required this.selectedTabId,
    required this.onTabSelected,
  });

  final String? selectedTabId;
  final void Function(String tabId) onTabSelected;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final l = AppLocalizations.of(context);

    var tabs = NavTabs.visible;
    var overflow = const <NavTab>[];
    if (tabs.length > NavTabs.maxAssigned) {
      overflow = tabs.sublist(NavTabs.maxAssigned - 1);
      tabs = tabs.sublist(0, NavTabs.maxAssigned - 1);
    }
    // Группы слева/справа от центра - по порядку реестра относительно
    // слота кнопки-действия.
    final captureIdx = NavTabs.all.indexOf(NavTabs.capture);
    final left = tabs
        .where((t) => NavTabs.all.indexOf(t) < captureIdx)
        .toList();
    final right = tabs
        .where((t) => NavTabs.all.indexOf(t) > captureIdx)
        .toList();

    return SafeArea(
      top: false,
      child: SizedBox(
        height: 52,
        child: Material(
          color: palette.card,
          child: Row(
            children: [
              for (final tab in left)
                Expanded(
                  child: _NavTabButton(
                    key: UiKeys.navTab(tab.id),
                    tab: tab,
                    label: NavTabs.label(l, tab),
                    selected: tab.id == selectedTabId,
                    palette: palette,
                    onTap: () => onTabSelected(tab.id),
                  ),
                ),
              if (overflow.isNotEmpty)
                Expanded(
                  child: _NavMoreButton(
                    overflow: overflow,
                    palette: palette,
                    label: l.navTabMore,
                  ),
                ),
              // Центр: слот кнопки-действия «Записать мысль» - до шага 16
              // пуст (D1), место зарезервировано за центром бара.
              const SizedBox(width: 64),
              for (final tab in right)
                Expanded(
                  child: _NavTabButton(
                    key: UiKeys.navTab(tab.id),
                    tab: tab,
                    label: NavTabs.label(l, tab),
                    selected: tab.id == selectedTabId,
                    palette: palette,
                    onTap: () => onTabSelected(tab.id),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Кнопка вкладки: иконка + подпись, выбранная - акцентом (стиль _DockTab).
class _NavTabButton extends StatelessWidget {
  const _NavTabButton({
    super.key,
    required this.tab,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final NavTab tab;
  final String label;
  final bool selected;
  final TimelinePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? TimelinePalette.accent : palette.textSecondary;
    return InkWell(
      onTap: onTap,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(tab.icon, size: 22, color: color),
            const SizedBox(height: 3),
            // FittedBox: подпись не ломает раскладку на крупном шрифте -
            // ужимается вместо RenderFlex overflow.
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// «Ещё» - при заполнении лимита назначений: остальные вкладки в меню.
class _NavMoreButton extends StatelessWidget {
  const _NavMoreButton({
    required this.overflow,
    required this.palette,
    required this.label,
  });

  final List<NavTab> overflow;
  final TimelinePalette palette;
  final String label;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        // Бар и его колбэк ловим до await: после асинхронного разрыва
        // context меню использовать нельзя (use_build_context_synchronously).
        final bar = context.findAncestorWidgetOfExactType<NavTabBar>();
        final box = context.findRenderObject()! as RenderBox;
        final origin = box.localToGlobal(Offset.zero);
        final width = MediaQuery.of(context).size.width;
        final tabId = await showMenu<String>(
          context: context,
          position: RelativeRect.fromLTRB(
            origin.dx,
            origin.dy - 8,
            width - origin.dx - box.size.width,
            0,
          ),
          items: [
            for (final tab in overflow)
              PopupMenuItem(
                value: tab.id,
                child: Row(
                  children: [
                    Icon(tab.icon,
                        size: 20, color: palette.textSecondary),
                    const SizedBox(width: 10),
                    Text(NavTabs.label(AppLocalizations.of(context), tab)),
                  ],
                ),
              ),
          ],
        );
        if (tabId != null && bar != null) {
          bar.onTabSelected(tabId);
        }
      },
      child: Semantics(
        button: true,
        label: label,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.more_horiz, size: 22, color: palette.textSecondary),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Каркас приложения: один экземпляр над навигатором.
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.repository,
    required this.child,
    this.selectedTabId,
    this.onTabSelected,
  });

  final Repository repository;

  /// Навигатор со страницами истории переходов (body каркаса).
  final Widget child;

  /// Вкладка текущей записи истории; null - бар не рисуется (сплэш, логин,
  /// страницы без вкладки: 52dp вместо 148dp).
  final String? selectedTabId;

  final void Function(String tabId)? onTabSelected;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  late int _syncBlockedSubscription;

  // Баннер закрыт пользователем до конца текущей блокировки.
  bool _syncBannerDismissed = false;

  @override
  void initState() {
    super.initState();
    _syncBlockedSubscription =
        widget.repository.addSyncBlockedListener(_onSyncBlocked);
  }

  @override
  void didUpdateWidget(AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, widget.repository)) {
      // Тесты подменяют репозиторий делегата после сборки: слушатель
      // переезжает на актуальный экземпляр.
      oldWidget.repository.removeSyncBlockedListener(_syncBlockedSubscription);
      _syncBlockedSubscription =
          widget.repository.addSyncBlockedListener(_onSyncBlocked);
    }
  }

  @override
  void dispose() {
    widget.repository.removeSyncBlockedListener(_syncBlockedSubscription);
    super.dispose();
  }

  /// Баннер блокировки синхронизации (переехал из HomePage, шаг 32): когда
  /// правки не уходят в облако из-за отсутствия аккаунта, репозиторий
  /// сообщает об этом один раз при переходе и снимает после подтверждённого
  /// сервером цикла; закрытый пользователем баннер возвращается только со
  /// следующей блокировкой. Каркас живёт весь запуск - баннер виден на любой
  /// вкладке.
  void _onSyncBlocked(String? code) {
    if (!mounted) return;
    // Баннер живёт в мессенджере приложения и переживёт каркас, поэтому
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
    // Тексты есть для блокировки аккаунта и замка схемы; другие коды
    // репозиторий пока не сообщает.
    if (code != 'not-authenticated' && code != kSyncBlockedSchemaTooNew) {
      return;
    }
    if (_syncBannerDismissed) return;
    final l = AppLocalizations.of(context);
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
            Text(
              code == kSyncBlockedSchemaTooNew
                  ? l.syncBlockedSchemaBody
                  : l.syncBlockedAuthBody,
            ),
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
    final showBar =
        widget.selectedTabId != null && widget.onTabSelected != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Точка раскладки каркаса (RFC #191, этап 1): на Expanded рельс
        // заменяет нижний бар, вкладки те же из реестра NavTabs.
        final showRail = showBar &&
            // Рельсу fluent-фреймворк рисует от двух назначений: при меньшем
            // числе видимых вкладок остаёмся на нижнем баре (он переживает).
            NavTabs.visible.length >= 2 &&
            AdaptiveBreakpoints.of(constraints.maxWidth) ==
                AdaptiveSlot.expanded;
        return Scaffold(
          // Клавиатуру обрабатывают вложенные Scaffold'ы страниц, как и до
          // каркаса: без этой строки сжатие применялось бы дважды, а бар
          // уезжал бы вверх вместе с клавиатурой.
          resizeToAvoidBottomInset: false,
          body: showRail
              ? Row(
                  children: [
                    NavTabRail(
                      selectedTabId: widget.selectedTabId,
                      onTabSelected: widget.onTabSelected!,
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: TimelinePalette.of(Theme.of(context).brightness)
                          .border,
                    ),
                    Expanded(child: widget.child),
                  ],
                )
              : widget.child,
          bottomNavigationBar: showBar && !showRail
              ? NavTabBar(
                  selectedTabId: widget.selectedTabId,
                  onTabSelected: widget.onTabSelected!,
                )
              : null,
        );
      },
    );
  }
}

/// NavigationRail каркаса (RFC #191, этап 1): вкладки того же реестра
/// [NavTabs.visible], что и нижний бар. Показывается на Expanded
/// (> 1024dp) вместо бара; прыжок вкладкой идёт через тот же
/// [AppShell.onTabSelected] (делегатский selectTab, D9) - запись истории.
///
/// Лимит «Ещё» нижнего бара ([NavTabs.maxAssigned]) на рельсе не нужен:
/// вертикального места хватает всем видимым вкладкам; слот кнопки-действия
/// `capture` (шаг 16) встанет в [NavigationRail.leading].
class NavTabRail extends StatelessWidget {
  const NavTabRail({
    super.key,
    required this.selectedTabId,
    required this.onTabSelected,
  });

  final String? selectedTabId;
  final void Function(String tabId) onTabSelected;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final l = AppLocalizations.of(context);
    final tabs = NavTabs.visible;
    var selectedIndex = -1;
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i].id == selectedTabId) selectedIndex = i;
    }
    return NavigationRail(
      backgroundColor: palette.card,
      selectedIndex: selectedIndex >= 0 ? selectedIndex : null,
      onDestinationSelected: (i) => onTabSelected(tabs[i].id),
      // Подписи под иконками всегда: вкладки - пункты навигации, не тултипы.
      labelType: NavigationRailLabelType.all,
      // Вкладки сверху: рельс - каталог назначений, не плавающая панель.
      groupAlignment: 0,
      indicatorColor: palette.chipBg,
      destinations: [
        for (final tab in tabs)
          NavigationRailDestination(
            icon: Icon(tab.icon, size: 22, color: palette.textSecondary),
            selectedIcon: Icon(
              tab.icon,
              size: 22,
              color: TimelinePalette.accent,
            ),
            label: Text(
              NavTabs.label(l, tab),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }
}
