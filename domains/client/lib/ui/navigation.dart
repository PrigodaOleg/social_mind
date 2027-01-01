import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:kinnee/repository/repository.dart';

import 'app_shell.dart';
import 'base_href.dart';


// Изменяем штатный навигатор, чтобы переопределить вызовы pushNamed для совмещения
// декларативного и динамического подхода к управлению стеком навигации.
// Все эти приседания приходится делать ради того, чтобы можно было инициализировать
// стек навигатора сохраненным ранее стеком в репозитории.
// Этот стек может быть сохранен в рамках другой сессии использования на других устройствах.
class AppNavigator extends Navigator {
  const AppNavigator({
    super.key,
    super.pages,
    super.onDidRemovePage
  }) : super();

  @override
  NavigatorState createState() => AppNavigatorState();
}

class AppNavigatorState extends NavigatorState {

  AppRouterDelegate? get _maybeRouterDelegate {
    try {
      return Router.of(context).routerDelegate as AppRouterDelegate;
    } catch (_) {
      // Навигатор вне Router (изолированные страницы в тестах) - истории нет.
      return null;
    }
  }

  @override
  Future<T?> pushNamed<T extends Object?>(String routeName, {Object? arguments}) {
    final appRouterDelegate = Router.of(context).routerDelegate as AppRouterDelegate;
    return appRouterDelegate.pushNamed(routeName, arguments: arguments);
  }

  @override
  Future<T?> pushReplacementNamed<T extends Object?, TO extends Object?>(String routeName, {TO? result, Object? arguments}) {
    final appRouterDelegate = Router.of(context).routerDelegate as AppRouterDelegate;
    return appRouterDelegate.pushReplacementNamed(routeName, arguments: arguments);
  }

  @override
  Future<T?> pushNamedAndRemoveUntil<T extends Object?>(
    String newRouteName,
    RoutePredicate predicate,
    {Object? arguments}
  ) {
    // В router-режиме страницы строит делегат (pages: без onGenerateRoute) -
    // штатный NavigatorState._routeNamed недоступен и кидает null-check.
    // Выход/чистка стека (логаут) = полный replace стека на целевую страницу;
    // predicate не применяется (вызовы с ним в проекте чистят стек целиком).
    final args = arguments is Map<String, dynamic> ? arguments : <String, dynamic>{};
    replaceNavigationStack([NavStackEntry(newRouteName, args)]);
    return Future<T?>.value(null);
  }

  void replaceNavigationStack(List<NavStackEntry> navStack) {
    final appRouterDelegate = Router.of(context).routerDelegate as AppRouterDelegate;
    appRouterDelegate.replaceNavigationStack(navStack);
  }

  /// Отложить восстановление стека до запроса навигации самого splash
  /// (см. [AppRouterDelegate.restoreNavigationStackAfterSplash]).
  void restoreNavigationStackAfterSplash(List<NavStackEntry> navStack) {
    final appRouterDelegate = Router.of(context).routerDelegate as AppRouterDelegate;
    appRouterDelegate.restoreNavigationStackAfterSplash(navStack);
  }

  // == История переходов каркаса (шаг 32). Делегат живёт под Router; страницы
  // вызывают эти методы для шеврона/«вперёд»/упора от края. Вне Router
  // (MaterialApp(home:) в изолированных тестах страниц) история недоступна:
  // [historyListenable] - null, предикаты - false, действия - no-op. ==

  /// Делегат как Listenable: страницы перерисовывают зависимые от истории
  /// части (например, шеврон таймлайна) при её изменении.
  Listenable? get historyListenable => _maybeRouterDelegate;

  bool get canHistoryBack => _maybeRouterDelegate?.canGoBack ?? false;
  bool get canHistoryForward => _maybeRouterDelegate?.canGoForward ?? false;

  void historyBack() => _maybeRouterDelegate?.historyBack();
  void historyForward() => _maybeRouterDelegate?.historyForward();

  /// Прыжок вкладкой нижнего бара (D9).
  void selectNavTab(String tabId) => _maybeRouterDelegate?.selectTab(tabId);

  /// Выход: корень [login], история стёрта (D3/§3 дизайн-дока шага 32).
  void logout() => _maybeRouterDelegate?.logout();
}

// Класс для парсинга информации о маршруте
class AppRouteInformationParser extends RouteInformationParser<Uri> {
  @override
  Future<Uri> parseRouteInformation(RouteInformation routeInformation) async {
    final uri = routeInformation.uri;

    // Определение маршрута на основе URL
    // Здесь мы как будто бы и должны навернуть логику с анализом маршрута,
    // который приезжает из адресной строки браузера

    return uri;
  }
  @override
  RouteInformation? restoreRouteInformation(Uri configuration) {
    // Отображаем в адресной строке честный маршрут
    return RouteInformation(uri: configuration);
  }
}


// Класс для определения маршрутов
class AppRouterDelegate extends RouterDelegate<Uri>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<Uri> {
  final GlobalKey<AppNavigatorState> _navigatorKey;

AppRouterDelegate({
    required routes,
    required this.unknownRoute,
    required this.initialRoute,
    this.loginRoutePath = '/login'
  }) : 
    _navigatorKey = GlobalKey<AppNavigatorState>(),
    _routePath = Uri.parse(initialRoute.path),
    navStack = [NavStackEntry(initialRoute.path, initialRoute.args)],
    _routes = {initialRoute.path: initialRoute.constructor}..addAll(routes)
  ;

  // Маршрут логина (строкой, чтобы navigation.dart не зависел от страниц):
  // на него уходит стек, когда веб-ссылка пришла без локального пользователя.
  final String loginRoutePath;

  // Отложенная цель веб-ссылки: холодный старт или отсутствие пользователя.
  NavStackEntry? _pendingLink;

  // Стек, восстановленный splash-экраном после фоновой задачи (locateUser).
  // Применяется не сразу, а по запросу навигации самого splash -
  // pushReplacementNamed с пустым именем. Пакет сплеша после завершения
  // задачи ждёт ещё `duration` и зовёт навигацию на собственном context:
  // мгновенная замена стека размонтировала splash, и запрос приходил на
  // мёртвый context (в лог уходило "error in jump to next screen ... Null
  // check operator used on a null value", хотя стек уже был восстановлен).
  List<NavStackEntry>? _pendingRestoredStack;

  @override
  GlobalKey<AppNavigatorState> get navigatorKey => _navigatorKey;

  Uri _routePath;

  @override
  Uri get currentConfiguration => _routePath;

  Repository repository = Repository();

  // Таблица соответствия имени маршрута конструктору его страницы и его аргументам
  final Map<String, Function> _routes;
  ({String path, Function constructor, Map<String, dynamic> args}) unknownRoute;
  ({String path, Function constructor, Map<String, dynamic> args}) initialRoute;

  // == История переходов (шаг 32, §3 дизайн-дока): ==
  // [navStack] - ветка «назад»: записи по порядку, текущий экран - последний,
  // курсор на нём. Формат сохранённого lastNavStack прежний (+ аддитивная
  // метка tab у записи).
  // [_forward] - ветка «вперёд» (за курсором), ближайшая запись - первая.
  // Сохраняется отдельной записью lastNavStackForward; старый клиент её
  // игнорирует.
  List<NavStackEntry> navStack;
  final List<NavStackEntry> _forward = <NavStackEntry>[];

  /// Лимиты истории: 50 записей позади курсора, 20 впереди (§3).
  static const int kMaxBackEntries = 50;
  static const int kMaxForwardEntries = 20;

  /// Сколько последних записей ветки «назад» держать смонтированными:
  /// возврат по ним мгновенный. Глубже - только записи, страница
  /// пересоздаётся при возврате; «вперёд» - всегда пересоздание.
  static const int kMountedPages = 4;

  bool get canGoBack => navStack.length > 1;
  bool get canGoForward => _forward.isNotEmpty;

  /// Размер ветки «вперёд» (тесты лимитов истории).
  @visibleForTesting
  int get forwardCount => _forward.length;

  /// Вкладка текущей записи истории: метка записи, из её пути (корень
  /// вкладки) или ближайшей записи позади с известной вкладкой. Логин/сплэш/
  /// неизвестный путь - барьер: бар на них не показывается.
  String? get currentTabId {
    for (var i = navStack.length - 1; i >= 0; i--) {
      final entry = navStack[i];
      if (_isNonTabPath(entry.path)) return null;
      final id = entry.tab ?? NavTabs.idOfPath(entry.path);
      if (id != null) return id;
    }
    return null;
  }

  // Путь без вкладки (бар на нём скрыт и вкладку он не наследует).
  bool _isNonTabPath(String path) =>
      path == loginRoutePath ||
      path == initialRoute.path ||
      path == unknownRoute.path;

  // Метка вкладки новой записи: корень вкладки - своя вкладка; логин/сплэш/
  // неизвестный путь - без метки; остальное наследует вкладку головы истории
  // (страницы, открытые из вкладки, остаются на её баре).
  String? _inheritTab(String path) {
    final own = NavTabs.idOfPath(path);
    if (own != null) return own;
    if (_isNonTabPath(path)) return null;
    return currentTabId;
  }

  // Сохранение истории: ветка «назад» - прежний ключ lastNavStack (старый
  // клиент читает её как раньше), ветка «вперёд» - отдельная запись
  // lastNavStackForward. Ключ "type" в записях не появляется: читатель
  // операционных записей тракует его как тип модели (isar_storage.dart).
  void _persist() {
    repository.lastNavStack = navStack;
    try {
      unawaited(repository.localStorage.storeOpItem(
        'lastNavStackForward',
        List<NavStackEntry>.of(_forward),
      ));
    } catch (_) {
      // Хранилище не готово - история останется только в памяти.
    }
  }

  // Ветка «вперёд» из хранилища; /splash и пути вне таблицы выбрасываются,
  // как и в ветке «назад».
  List<NavStackEntry> _readForwardBranch() {
    try {
      final stored = repository.localStorage.getOpItem('lastNavStackForward');
      if (stored is List) {
        return [
          for (final e in stored.cast<NavStackEntry>())
            if (e.path != initialRoute.path && _routes.containsKey(e.path)) e,
        ];
      }
    } catch (_) {
      // Хранилище не готово - ветки нет.
    }
    return [];
  }

  // Событие удаления страницы может прийти от настоящего pop головы
  // (Navigator.pop/maybePop из кода страницы - например, BackButton
  // AppBar'а) или при перестроении страниц самим делегатом. Страницы - это
  // окно последних kMountedPages записей ветки «назад»: уход страницы из
  // окна (углубление истории) и перестановки делегата историю не меняют
  // (запись уже убрана или лежит глубже головы). Прямой pop головы означает
  // «история назад».
  void handlePageRemoved(Page<Object?> page) {
    final entry = page.key is ObjectKey ? (page.key as ObjectKey).value : null;
    if (entry is NavStackEntry &&
        navStack.isNotEmpty &&
        identical(entry, navStack.last)) {
      historyBack();
    }
    // Стек не должен быть пустым: Navigator не принимает пустой список
    // страниц (прямой pop единственной страницы оставил бы навигатор без
    // страниц - возвращаем стартовый маршрут).
    if (navStack.isEmpty) {
      navStack.add(NavStackEntry(initialRoute.path, initialRoute.args));
      _persist();
    }
    _routePath = Uri.parse(navStack.last.path);
    notifyListeners();
  }

  // == История: назад/вперёд. ==

  /// «Назад»: курсор сдвигается, запись уходит в ветку «вперёд».
  /// В начале истории - выход из приложения (D3).
  void historyBack() {
    if (canGoBack) {
      _forward.insert(0, navStack.removeLast());
      if (_forward.length > kMaxForwardEntries) {
        // Лимит «вперёд»: самые далёкие записи ветки теряются.
        _forward.removeLast();
      }
      _routePath = Uri.parse(navStack.last.path);
      _persist();
      notifyListeners();
      return;
    }
    unawaited(SystemNavigator.pop());
  }

  /// «Вперёд»: ближайшая запись ветки возвращается под курсор.
  void historyForward() {
    if (!canGoForward) return;
    navStack.add(_forward.removeAt(0));
    if (navStack.length > kMaxBackEntries + 1) {
      // Лимит «назад»: самые старые записи теряются.
      navStack.removeAt(0);
    }
    _routePath = Uri.parse(navStack.last.path);
    _persist();
    notifyListeners();
  }

  /// Системный «назад» = история назад (§3). Модальные листы и диалоги
  /// перехватывают back раньше делегата штатно, до каркаса не доходит.
  @override
  Future<bool> popRoute() async {
    if (canGoBack) {
      historyBack();
      return true;
    }
    // В начале истории «назад» выходит из приложения (D3).
    await SystemNavigator.pop();
    return true;
  }

  // == История: «открыть экран». ==

  /// «Открыть экран» (§3): запись встаёт после курсора, ветка «вперёд»
  /// срезается. Единый путь переходов: pushNamed, прыжок вкладкой,
  /// внешние цели ([openExternalEntry]).
  void openScreen(NavStackEntry entry, {Uri? routePath}) {
    _forward.clear();
    navStack.add(entry);
    if (navStack.length > kMaxBackEntries + 1) {
      navStack.removeAt(0);
    }
    _routePath = routePath ?? Uri.parse(entry.path);
    _persist();
    notifyListeners();
  }

  /// «Открыть экран» для внешних целей - диплинк и тап по уведомлению (D8):
  /// цель ложится поверх головы истории, «назад» возвращает на страницу,
  /// что была в голове. Один вход внешней навигации.
  void openExternalEntry(NavStackEntry entry, {Uri? routePath}) =>
      openScreen(entry, routePath: routePath);

  /// Прыжок вкладкой - тоже запись истории (D9): чужая вкладка - её последнее
  /// место (ближайшая запись этой вкладки позади курсора; нет - корень),
  /// своя - корень. «Назад» отменяет прыжок, «вперёд» возвращает.
  void selectTab(String tabId) {
    final tab = NavTabs.byId(tabId);
    if (tab == null || !tab.visible || navStack.isEmpty) return;
    // Кнопка-действие «Ядро» (шаг 16) вкладкой не выбирается: тап по ней
    // открывает лист захвата, маршрут /capture - контракт внешних точек.
    if (!NavTabs.isSelectable(tab)) return;
    final head = navStack.last;
    if (currentTabId == tabId) {
      // Своя вкладка: в корне этой вкладки - прыжок не спамит историю.
      if (head.path == tab.rootPath && head.args.isEmpty) return;
      openScreen(NavStackEntry(tab.rootPath, {}, tab: tabId));
      return;
    }
    // Чужая вкладка: последнее место позади курсора.
    for (var i = navStack.length - 2; i >= 0; i--) {
      final entry = navStack[i];
      if ((entry.tab ?? NavTabs.idOfPath(entry.path)) == tabId) {
        final target = entry.copy()..tab = tabId;
        openScreen(target);
        return;
      }
    }
    openScreen(NavStackEntry(tab.rootPath, {}, tab: tabId));
  }

  @override
  Widget build(BuildContext context) {
    // Стек навигатора - окно последних kMountedPages записей ветки «назад»
    // (§3): возврат по смонтированным мгновенный, глубже - пересоздание.
    final first =
        navStack.length > kMountedPages ? navStack.length - kMountedPages : 0;
    return AppShell(
      repository: repository,
      selectedTabId: currentTabId,
      onTabSelected: selectTab,
      child: AppNavigator(
        key: navigatorKey,
        pages: [
          for (var i = first; i < navStack.length; i++)
            MaterialPage(
              key: ObjectKey(navStack[i]),
              child: _buildPage(
                _routes[navStack[i].path] ?? unknownRoute.constructor,
                navStack[i].path,
                _routes[navStack[i].path] != null
                    ? navStack[i].args
                    : unknownRoute.args,
              ),
            )
        ],
        onDidRemovePage: handlePageRemoved,
      ),
    );
  }

  /// Сборка страницы из записи истории. Stale-записи (страница изменила
  /// набор аргументов между сохранением стека и сборкой - например,
  /// сломанная запись '(/settings, {id: mesh})' с устройства до фикса
  /// свёртки вложенных путей) заживляют сборкой без аргументов: страница
  /// умеет строиться сама, потеря id при возврате по истории безвозвратна
  /// только для записи, у которой аргументы больше не имеют смысла.
  Widget _buildPage(Function constructor, String path, Map args) {
    try {
      return Function.apply(
        constructor,
        [repository],
        args.map((key, value) => MapEntry(Symbol(key), value)),
      ) as Widget;
    } on NoSuchMethodError catch (error) {
      print('Page $path rejected stale args, rebuilding without them: $error');
      return Function.apply(constructor, [repository]) as Widget;
    }
  }

  // Преобразуем веб-ссылку в запись стека: известный маршрут - как есть,
  // вложенный ('/task_list/<id>') - маршрут с id последнего сегмента,
  // все остальное - UnknownPage.
  NavStackEntry _entryFromUri(Uri uri) {
    final path = uri.path;
    if (_routes.containsKey(path)) {
      return NavStackEntry(path, {...uri.queryParameters});
    }
    final rootRoute = path.substring(0, path.lastIndexOf('/'));
    if (rootRoute.isNotEmpty && _routes.containsKey(rootRoute)) {
      return NavStackEntry(rootRoute, {'id': uri.path.split('/').last, ...uri.queryParameters});
    }
    return NavStackEntry(unknownRoute.path, {});
  }

  @override
  Future<void> setNewRoutePath(Uri path) async {
    // Ссылки на web приходят от app_links как полный location.href страницы,
    // т.е. с путем деплоя (<base href>, например /social_mind/). Router же
    // оперирует маршрутами без этого префикса, а стратегия путей добавит его
    // при выводе в адресную строку - без срезания путь задваивается
    // (/social_mind/social_mind/login на GitHub Pages).
    var basePath = Uri.tryParse(appBaseHref() ?? '')?.path ?? '';
    if (basePath.isNotEmpty && !basePath.endsWith('/')) basePath = '$basePath/';
    if (basePath.length > 1 && path.path.startsWith(basePath)) {
      final stripped = path.path.substring(basePath.length);
      path = path.replace(path: stripped.isEmpty ? '/' : stripped);
    }
    // Защита стартового сплеша: '/' и '/splash' не перестраивают стек.
    if (path.path == '/' || path.path == initialRoute.path || path.path.isEmpty) {
      _routePath = path;
      return;
    }
    final entry = _entryFromUri(path);
    // Холодный старт: репозиторий еще не инициализирован (splash выполняет
    // locateUser) - запоминаем цель, стек не трогаем.
    if (repository.late) {
      _pendingLink = entry;
      _routePath = path;
      return;
    }
    if (repository.myId == null) {
      // Нет пользователя: сначала логин, цель ссылки применится после входа.
      _pendingLink = entry;
      navStack
        ..clear()
        ..add(NavStackEntry(loginRoutePath, {}));
      _forward.clear();
      _routePath = path;
      notifyListeners();
      return;
    }
    // Тёплое приложение: цель ложится поверх головы истории (D8). Ссылка,
    // пришедшая до применения восстановленного splash'ем стека, применяется
    // поверх него самой заменой стека.
    if (_pendingRestoredStack != null) {
      _pendingLink = entry;
      _routePath = path;
      notifyListeners();
    } else {
      openExternalEntry(entry, routePath: path);
    }
  }

  // Разбор именованного маршрута: последний сегмент вложенного пути - id,
  // query-параметры - аргументы.
  ({NavStackEntry entry, Uri uri}) _parseRouteName(
    String routeName,
    Object? arguments,
  ) {
    final uri = Uri.parse(routeName);
    final symbolArguments = (arguments ?? Map<String, dynamic>()) as Map<String, dynamic>;

    // Зарегистрированный маршрут - самостоятельная страница: свёртка
    // «последний сегмент = id» (для '/tasklist/<id>') к нему не применяется,
    // иначе '/settings/mesh' давал бы SettingsPage({id: 'mesh'}) -
    // NoSuchMethodError и серый экран на каждом открытии (баг 30.12, PR 3).
    if (_routes.containsKey(uri.path)) {
      return (
        entry: NavStackEntry(
          uri.path,
          {...symbolArguments, ...uri.queryParameters},
          tab: _inheritTab(uri.path),
        ),
        uri: uri,
      );
    }

    // Достаем идентификатор из маршрута
    final id = uri.path.split('/').last;
    final rootRoute = uri.path.substring(0, uri.path.lastIndexOf('/'));
    var rootPath = uri.path;
    if (rootRoute.isNotEmpty) {
      symbolArguments['id'] = id;
      rootPath = rootRoute;
    }

    // Достаем параметры
    if (uri.hasQuery) symbolArguments.addAll(uri.queryParameters);

    return (
      entry: NavStackEntry(rootPath, symbolArguments, tab: _inheritTab(rootPath)),
      uri: uri,
    );
  }

  Future<T?> pushNamed<T extends Object?>(
    String routeName, {
    Object? arguments,
  }) async {
    // Сюда перенаправляется PushNamed из навигатора (или его состояния),
    // чтобы тут можно было занавигироваться в декларативном режиме,
    // но по именованному линку
    final parsed = _parseRouteName(routeName, arguments);

    // «Открыть экран»: ветка «вперёд» срезается, запись - в историю.
    openScreen(parsed.entry, routePath: parsed.uri);

    return null;
  }

  Future<T?> pushReplacementNamed<
    T extends Object?,
    TO extends Object?
  >(String routeName, {TO? result, Object? arguments}) async {
    if (routeName.isEmpty) {
      // Запрос навигации самого splash: применяем отложенный стек
      // (см. [restoreNavigationStackAfterSplash]).
      final restored = _pendingRestoredStack;
      _pendingRestoredStack = null;
      if (restored != null) {
        replaceNavigationStack(restored);
      } else {
        notifyListeners();
      }
      return null;
    }
    // Вход выполнен (pushReplacementNamed(loginRoute) вызывается после set me):
    // применяем отложенную цель веб-ссылки, если она была.
    if (routeName == loginRoutePath && _pendingLink != null && repository.myId != null) {
      final target = _pendingLink!;
      _pendingLink = null;
      navStack.removeLast();
      openScreen(target);
      return null;
    }
    // Замена головы (логин -> целевой экран): запись подменяется, история
    // до неё сохраняется.
    if (navStack.isNotEmpty) navStack.removeLast();
    return pushNamed(routeName, arguments: arguments);
  }

  /// Выход (§3, D3): корень [login], история стёрта - заодно чужая история
  /// при смене пользователя. Заменяет pushNamedAndRemoveUntil(Login).
  void logout() {
    repository.myId = null;
    navStack
      ..clear()
      ..add(NavStackEntry(loginRoutePath, {}));
    _forward.clear();
    _persist();
    notifyListeners();
  }

  /// Восстановление сохранённой истории (splash, шаг 32): /splash и пути вне
  /// таблицы маршрутов выбрасываются (§5 миграции), ветка «вперёд» читается
  /// из своей записи, курсор - на голове ветки «назад».
  replaceNavigationStack(List<NavStackEntry> newNavStack) {
    // Когда чистить нечего, список сохраняется как есть (identity-потребители).
    final needsCleaning = newNavStack.any(
      (e) => e.path == initialRoute.path || !_routes.containsKey(e.path),
    );
    navStack = needsCleaning
        ? [
            for (final e in newNavStack)
              if (e.path != initialRoute.path && _routes.containsKey(e.path)) e,
          ]
        : newNavStack;
    _forward
      ..clear()
      ..addAll(_readForwardBranch());
    // Первый вход при пустой истории - «Сводка» (D2).
    if (navStack.isEmpty && repository.myId != null && _pendingLink == null) {
      final dashboard = NavTabs.byId('dashboard');
      if (dashboard != null) {
        navStack.add(NavStackEntry(dashboard.rootPath, {}, tab: dashboard.id));
      }
    }
    // Держим маршрут-конфигурацию согласованной с восстановленным стеком,
    // иначе после восстановления URL/глубокие ссылки остаются на '/splash'.
    // Ссылка, пришедшая на холодном старте, ложится поверх восстановленного
    // стека.
    if (_pendingLink != null && repository.myId != null) {
      navStack.add(_pendingLink!);
      _pendingLink = null;
    }
    if (navStack.isNotEmpty) {
      _routePath = Uri.parse(navStack.last.path);
    }
    // Восстановленная история переписывается в актуальном формате.
    _persist();
    notifyListeners();
  }

  /// Запомнить стек, восстановленный splash-экраном. В отличие от
  /// [replaceNavigationStack], не перестраивает стек немедленно: его применит
  /// [pushReplacementNamed] с пустым именем - запрос навигации самого splash,
  /// пока тот ещё в дереве.
  void restoreNavigationStackAfterSplash(List<NavStackEntry> navStack) {
    _pendingRestoredStack = navStack;
  }
}
