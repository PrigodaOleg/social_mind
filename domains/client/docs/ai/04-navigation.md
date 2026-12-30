# Навигация: роутинг, экраны, вложенность, параметры, deeplinks, сохранение истории

## Библиотека и точка настройки роутинга

- Роутинг реализован вручную на `Router`/`RouterDelegate`/`RouteInformationParser` из `package:flutter/material.dart`, сторонняя библиотека роутинга (`go_router` и т.п.) не используется — классы объявлены в `lib/ui/navigation.dart:10-179`.
- Корневой виджет подключает роутинг через `MaterialApp.router(routerDelegate: AppRouterDelegate(...), routeInformationParser: AppRouteInformationParser())` — `lib/app.dart:34, 45-65`.
- Веб-URL-стратегия задаётся в точке входа: `usePathUrlStrategy()` из `package:flutter_web_plugins/url_strategy.dart` — `lib/main.dart:7, 12`.

## Основные классы навигации

- `AppRouterDelegate extends RouterDelegate<Uri> with ChangeNotifier, PopNavigatorRouterDelegateMixin<Uri>` — держит таблицу маршрутов `_routes`, текущий путь `_routePath`, историю переходов (`navStack` — ветка «назад», `_forward` — ветка «вперёд») и единственный экземпляр `Repository repository = Repository();` — `lib/ui/navigation.dart`.
- `AppRouteInformationParser extends RouteInformationParser<Uri>` — преобразует `RouteInformation` в `Uri` без дополнительного разбора (`parseRouteInformation` просто возвращает `routeInformation.uri`) и восстанавливает адресную строку как есть.
- `AppNavigator extends Navigator` и `AppNavigatorState extends NavigatorState` переопределяют `pushNamed`/`pushReplacementNamed`, перенаправляя их в `AppRouterDelegate`, и добавляют `replaceNavigationStack(List<NavStackEntry>)`, `restoreNavigationStackAfterSplash(...)` и API истории переходов для страниц (`historyListenable`, `canHistoryBack/Forward`, `historyBack/Forward()`, `selectNavTab(...)`, `logout()`); вне Router'а (изолированные тесты страниц) история недоступна — предикаты false, действия no-op.
- `AppShell` (`lib/ui/app_shell.dart`) — каркас: `Scaffold` с нижним баром вкладок (`NavTabBar`) и баннером блокировки синхронизации; делегат оборачивает в него навигатор в `build` (см. раздел «Каркас и история переходов»).
- `NavStackEntry` (`lib/repository/navigation/navigation_stack.dart`) — запись истории с полями `path`, `args` и аддитивной меткой `tab` (вкладка каркаса, `null` — старый формат), с `toJson()`/`fromJson()`/`copy()` для сериализации и повторного посещения.

## Список экранов и их `routeName`

- `SplashScreen.routeName = '/splash'` — `lib/ui/pages/splash_screen.dart:9`.
- `LoginPage.routeName = '/login'` — `lib/ui/pages/login.dart:23`.
- `HomePage.routeName = '/home'` — `lib/ui/pages/home.dart:16`.
- `DomainListPage.routeName = '/domains'` — `lib/ui/pages/domain_list.dart:9`.
- `DomainContentPage.routeName = '/domain'` — `lib/ui/pages/domain_content.dart:9`.
- `TaskListPage.routeName = '/tasklist'` — `lib/ui/pages/task_list.dart:13`.
- `ContactListPage.routeName = '/contacts'` — `lib/ui/pages/contact_list.dart:10`.
- `UnknownPage.routeName = '/unknownpage'` — `lib/ui/pages/unknown_page.dart:8`.
- Дополнительные `routeName`, объявленные в классах страниц, но не включённые в таблицу `routes` в `lib/app.dart:56-63`: `CreateUserPage.routeName = '/create_user'` (`lib/ui/pages/login_user_create.dart:7`), `LoginUserExistingPage.routeName = '/login_user_existing'` (`lib/ui/pages/login_user_existing.dart:8`), `SaveUserCredentialsPage.routeName = '/save_credentials'` (`lib/ui/pages/login_user_save_credentials.dart:7`) — эти три страницы открываются не через `Navigator.pushNamed`, а через `showModalBottomSheet` (см. раздел «Вложенность»).

## Таблица маршрутов

- Таблица `routes` строится в `App.build` и передаётся в конструктор `AppRouterDelegate`: ключи — `LoginPage.routeName`, `HomePage.routeName`, `DomainListPage.routeName`, `DomainContentPage.routeName`, `TaskListPage.routeName`, `ContactListPage.routeName`, значения — конструкторы страниц (`LoginPage.new` и т.п.) — `lib/app.dart:45-64`.
- `AppRouterDelegate` добавляет в `_routes` ещё и `initialRoute.path` при создании: `_routes = {initialRoute.path: initialRoute.constructor}..addAll(routes)` — `lib/ui/navigation.dart:74`.
- Начальный маршрут задаётся отдельно как `initialRoute` — запись `(path: SplashScreen.routeName, constructor: SplashScreen.new, args: {...})` — `lib/app.dart:46-54`.
- Маршрут для не найденных путей задаётся как `unknownRoute` — `(args: {}, constructor: UnknownPage.new, path: UnknownPage.routeName)` — `lib/app.dart:55`.
- В `AppRouterDelegate.build` для каждого элемента `navStack` строится `MaterialPage`, конструктор страницы выбирается из `_routes[route.path] ?? unknownRoute.constructor`, при отсутствии маршрута используются аргументы `unknownRoute.args` — `lib/ui/navigation.dart:97-120`.

## Вложенность экранов

- Основной навигационный стек (`navStack`) — плоский список `NavStackEntry`, без вложенных `Navigator` для разделов приложения; единственный `AppNavigator` строится в `AppRouterDelegate.build` — `lib/ui/navigation.dart:99-119`.
- Вложенность реализуется через модальные листы поверх текущего экрана, а не через отдельный маршрут в `navStack`: `LoginPage` открывает `SaveUserCredentialsPage`, `LoginUserExistingPage`, `CreateUserPage` через `showModalBottomSheet(context: context, builder: (BuildContext context) => ...)` — `lib/ui/pages/login.dart:41-47, 61-67, 79-92`.
- Результат из вложенного модального экрана возвращается через `Navigator.pop(value)` и обрабатывается вызывающей стороной синхронно после `await showModalBottomSheet(...)`: `bool? isPerformed = await showModalBottomSheet(...); if (isPerformed == true) {...}` — `lib/ui/pages/login.dart:42-56`; `n.pop(true)`/`n.pop(false)` в `SaveUserCredentialsPage` — `lib/ui/pages/login_user_save_credentials.dart:21, 37, 42`; `n.pop(user)` в `CreateUserPageState` — `lib/ui/pages/login_user_create.dart:46, 67, 86`; `n.pop(tryingUser)` в `LoginUserExistingPage` — `lib/ui/pages/login_user_existing.dart:36`.
- Внутри страниц с BLoC используется двойная обёртка `BlocProvider` — внешняя создаёт BLoC на уровне `<Feature>Page`, внутренняя в `<Feature>View` добавляет стартовое событие и оборачивает `BlocBuilder`: `TaskListPage`/`TaskListView` — `lib/ui/pages/task_list.dart:27-46`.

## Передача параметров между экранами

- Каждая страница получает `Repository repository` как первый позиционный параметр конструктора, остальные параметры (`id`, `title`, `highlightTaskId`) — именованные опциональные: `TaskListPage(this.repository, {super.key, this.id, this.highlightTaskId})` — `lib/ui/pages/task_list.dart`; `DomainContentPage(this.repository, {super.key, this.id})` — `lib/ui/pages/domain_content.dart`.
- При построении `MaterialPage` в `AppRouterDelegate.build` аргументы страницы передаются через `Function.apply(constructor, [repository], route.args.map((key, value) => MapEntry(Symbol(key), value)))`, то есть ключи `Map<String, dynamic> args` конвертируются в именованные параметры конструктора по `Symbol` — `lib/ui/navigation.dart:104-110`.
- Переход с параметрами инициируется через `Navigator.of(context).pushNamed('${TaskListPage.routeName}/${domain.id}')` — путь с ID домена в конце — `lib/ui/pages/domain_content.dart:43`.
- `AppRouterDelegate.pushNamed` разбирает такой путь: берёт последний сегмент как `id`, обрезает `routeName` до родительского пути, если он не пуст, кладёт `id` в `symbolArguments['id']`, и добавляет `query`-параметры через `uri.queryParameters` — `lib/ui/navigation.dart:127-151`.
- Итоговая запись `NavStackEntry(routeName, symbolArguments)` добавляется в `navStack`, а сам `navStack` сохраняется в репозиторий при каждом переходе: `repository.lastNavStack = navStack;` — `lib/ui/navigation.dart:151-155`.
- `HomePage` инициирует переходы без параметров: `n.pushNamed(TaskListPage.routeName)`, `n.pushNamed(DomainListPage.routeName)`, `n.pushNamed(ContactListPage.routeName)`, `n.pushNamed(LoginPage.routeName)` — `lib/ui/pages/home.dart:137-176`.

## Deeplinks

- Отдельного парсинга deeplink-схем (например `kinnee://...`) не реализовано: `AppRouteInformationParser.parseRouteInformation` возвращает входной `Uri` без изменений — `lib/ui/navigation.dart:43-52`.
- Deeplink из веб-адресной строки распознаётся стандартным механизмом `MaterialApp.router` + `usePathUrlStrategy()`: путь `Uri` берётся из адресной строки браузера, `restoreRouteInformation` отображает текущий `_routePath` обратно в адресную строку без изменений — `lib/ui/navigation.dart:53-57`, `lib/main.dart:12`.
- Комментарий в коде фиксирует, что анализ входящего URL из браузера — предполагаемое, но нереализованное место: `// Здесь мы как будто бы и должны навернуть логику с анализом маршрута, который приезжает из адресной строки браузера` — `lib/ui/navigation.dart:47-49`.
- При переходе по прямой ссылке на несуществующий в локальном хранилище домен `DomainContentPage.build` обрабатывает случай `domain == null`, показывая кнопку перехода на `HomePage.routeName`, с комментарием `// Пока я не разобрался, что делать, мы пришли в это окно по прямой ссылке из WEB на домен, а его нет в репозитории` — `lib/ui/pages/domain_content.dart:23-31`.
- Сборка web publish-пути задаётся флагом `--base-href /social_mind/` в CI: `flutter build web --release --base-href /social_mind/ ...` — `.github/workflows/dart.yml:77-82`.

## Сохранение истории навигации между запусками

- История переходов = одна лента записей с курсором: ветка «назад» — `navStack` (текущий экран последний), ветка «вперёд» — `_forward` (ближайшая запись первая). Каждая мутация истории пишет обе ветки в репозиторий: `repository.lastNavStack = navStack` (старый ключ, формат прежний + аддитивная метка `tab`) и `repository.localStorage.storeOpItem('lastNavStackForward', _forward)` (ветка «вперёд», старый клиент её игнорирует) — `AppRouterDelegate._persist` в `lib/ui/navigation.dart`.
- Ключ `type` в JSON-записях истории не появляется никогда: читатель операционных записей (`isar_storage.dart`, `getOpItem`) трактует его как тип модели, и запись молча выбрасывается. Метка вкладки пишется под ключом `tab`.
- Лимиты истории: 50 записей позади курсора / 20 впереди (`kMaxBackEntries`/`kMaxForwardEntries`); при переполнении теряются самые старые записи ветки «назад» и самые далёкие — ветки «вперёд».
- Восстановление при запуске идёт через `SplashScreen`: `App.locateUser(repository)` вызывает `repository.init()` и возвращает сохранённую историю (пустая/нулевая история у вошедшего пользователя → корень «Сводки», D2) — `lib/app.dart`; splash запоминает её через `AppNavigatorState.restoreNavigationStackAfterSplash(lastNavStack)` и применяет по собственному запросу навигации (пустой `pushReplacementNamed`).
- `replaceNavigationStack` при восстановлении выбрасывает `/splash` и пути вне таблицы маршрутов (старый стек читается как есть), читает ветку «вперёд» из `lastNavStackForward` и переписывает историю в актуальном формате; когда чистить нечего, список сохраняется по identity.
- Вкладка записи без метки `tab` (старый формат) выводится из пути: корень вкладки — её вкладка (`NavTabs.idOfPath`); страницы без вкладки наследуют вкладку головы истории. Логин, сплэш и неизвестный путь — барьер: бар каркаса на них скрыт (`currentTabId == null`).

## Каркас и история переходов (шаг 32)

- Делегат строит каркас `AppShell` (`lib/ui/app_shell.dart`) поверх навигатора: нижний бар вкладок (`NavTabBar`, реестр `NavTabs`: id, путь-корень, иконка; слоты `search`/`state`/`graph`/`context` зарезервированы и скрыты, `capture` — кнопка-действие «Ядро» шага 16 (центр бара; вкладкой НЕ выбирается — `selectTab`/`NavTabs.isSelectable` её игнорируют, маршрут `/capture` — контракт внешних точек входа, диплинк — follow-up), `workshop` — вкладка «Мастерская» справа от центра с бейджем неразобранных (`WorkshopBadge`, счётчик `recording`/`raw_audio`/`transcribed`/`classified`), лимит 5 назначений + «Ещё») и баннер блокировки синхронизации (один слушатель на каркас, виден на любой вкладке — переехал из HomePage). Бар ≈52dp + SafeArea, на вкладке «Расписание» док таймлайна + бар суммарно 148dp: Scaffold каркаса снимает с body нижний отступ, `resizeToAvoidBottomInset: false` (клавиатуру обрабатывают вложенные Scaffold'ы страниц).
- «Открыть экран» (`openScreen`, единый путь для `pushNamed`, прыжка вкладкой и внешних целей): запись встаёт после курсора, ветка «вперёд» срезается. Запись наследует вкладку головы (корень вкладки — своя вкладка; логин/сплэш/неизвестный путь — без метки).
- «Назад» (`historyBack`): курсор сдвигается, запись уходит в ветку «вперёд»; в начале истории — выход из приложения (`SystemNavigator.pop`, D3). «Вперёд» (`historyForward`) — ближайшая запись ветки возвращается под курсором. Кнопка «вперёд» — в шапке таймлайна рядом с ←, только при непустой ветке (D10).
- Системный «назад» (`popRoute`), шеврон таймлайна и упор от края (`_LeftPullBack`) — «история назад», активны при наличии куда; страницы вызывают их через `AppNavigatorState.historyBack()`/`canHistoryBack`. Прямой pop головы страницы (`BackButton` AppBar'а → `maybePop`) конвертируется `handlePageRemoved` в «историю назад».
- Прыжок вкладкой (`selectTab`, D9) — тоже запись истории: чужая вкладка → её последнее место (ближайшая запись этой вкладки позади курсора, копия записи; нет — корень вкладки), своя → корень. «Назад» отменяет прыжок, «вперёд» возвращает.
- Диплинк и тап по уведомлением — «открыть экран» (D8): на тёплом приложении цель ложится поверх головы истории через `openExternalEntry`; ссылка, пришедшая до применения восстановленного стека, применяется поверх него самой заменой стека. Файл шага 28 (`PushNotificationService.onNotificationTap` → `setNewRoutePath`) не менялся — семантика внутри делегата.
- Пульс-подсветка тайла задачи (`/tasklist/<id>?highlightTaskId=`, `TaskListView`) идёт полные ~2,5 с **на глазах у пользователя**: страница ставит тайл на место (без дотяжки, если он уже в окне; иначе `ensureVisible` 300 мс) и только на переднем плане (`AppLifecycleState.resumed`) запускает окно; уход с переднего плана останавливает отсчёт, возврат продолжает с накопленного; отсчёт — кадрами тикера, а не настенным `Timer` от `initState` тайла. Иначе на iOS пульс сгорал невидимым: тап по уведомлению строит страницу ещё во время системного перехода на передний план (user-scenario #190, F2). Вторая причина невидимой подсветки — `autofocus` у поля каждого тайла: при открытии списка фокус получала первая задача, и `EditableText` прокручивал список к ней, отменяя прыжок к подсвеченной задаче ниже первого экрана (и поднимая клавиатуру на открытии списка); теперь автофокус — только новой безымянной задаче (`TaskListTile`, `autofocus: title.isEmpty`). Тесты — `test/task_list_highlight_test.dart`; рендер на устройстве — `integration_test/highlight_pulse_render_test.dart`.
- Рендер: стек навигатора — окно последних `kMountedPages = 4` записей ветки «назад» (возврат по ним мгновенный); глубже — только записи, страница пересоздаётся; «вперёд» — пересоздание.
- Выход (`AppNavigatorState.logout()` из HomeView; `pushNamedAndRemoveUntil(Login)` больше не используется): `repository.myId = null`, корень `[login]`, обе ветки истории стёрты и очищены в хранилище (заодно чужая история при смене пользователя).
- На Expanded (>1024dp) «Ядро» живёт в `NavigationRail.leading` рельса, назначениями идут видимые вкладки без `capture` (`app_shell.dart`, шаг 16).
