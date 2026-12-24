# Шаг 32-PR2: «Сводка» вместо «Доски» + «Группы» в пользовательских строках

- **Дата:** 24.12.2026
- **Ветка:** `feat/summary-pr2`, PR в `main` (НЕ мержить — ревью пользователя)
- **Характер:** плановый шаг 32, PR2 реализации — код по дизайн-доку ред. 3
  (`reports/32-frame-design.md` §2, §8.2, решения D6/D7); каркас PR1 (#152) влит.
- **Территория:** `home.dart` (Доска → Сводка), `user_profile.dart` («Выйти»),
  ARB en+ru, якоря тестов. Каркас/бар/историю (PR1), таймлайн, `repository.dart`,
  правила — не трогал.

## Что сделано

### «Сводка» (`lib/ui/pages/home.dart`)

- **Шапка:** аватар (байты из `getImage(me.avatarId)`, заглушка-персона) + имя
  (`me.name`, при пустом — подпись «Профиль пользователя» из ARB) → `/user_profile`;
  ⋮ — меню (`dashboardMoreMenu` · Ещё/More, tooltip = семантика): «Контакты»
  (`contactListPageName`), «Приглашения и знакомства» (`invitationsPageTitle`),
  «Правила уведомлений» (`menuNotificationRules` — новый ключ), «Профиль»
  (`userProfilePageName`). Редкие действия — вглубь (реш. №3, №5).
- **Секция «Группы»** (заголовок — `domainListPageName`): строки моих групп
  (`me.domainsIds` → `getModels<Domain>`, чтение на сборку — «Сводка» точка
  входа, не лента, P0-9) → `/domain/<id>`; строка «Все группы»
  (`dashboardAllGroups`, новый ключ) → `/domains`; пусто — подсказка
  «Групп пока нет — познакомьтесь по QR-коду» (`dashboardEmptyGroups`, новый
  ключ) → `/invitations`. Рамка секции — стиль таймлайна.
- **Секция «Списки задач»**: строка `taskListsPageName` → `/tasklists`.
- **Серый UUID убран** (D6); ID виден в профиле — там он уже есть как запись
  `id` с `isEditable: false` (`User.propsList`, `user_profile.dart` — без
  изменений).
- **Баннер блокировки синка не дублируется**: остался единственным в каркасе
  (`AppShell`, PR1).
- Стабильные якоря тестов — `Key` + семантика из ARB вместо иконок и UUID:
  `HomePage.headerKey/moreMenuKey/groupsSectionKey/emptyGroupsKey/allGroupsKey/
  taskListsKey`, `HomePage.groupKey(id)`; строки — `Semantics(button)` с
  подписью из ARB.

### «Выйти» — в профиль (`lib/ui/pages/user_profile.dart`)

- Разрушительная строка «Выйти» (`signOutKey`, `signOutAction` — ключ
  `boardExit` переименован) в конце списка записей профиля.
- Диалог подтверждения: `signOutConfirmTitle` («Выйти?») +
  `signOutConfirmBody` («Для повторного входа понадобятся ID и секрет.») —
  секрет не хранится, выход без предупреждения стоит доступа (§2).
- Вызов — метод делегата `AppNavigatorState.logout()` (корень `[login]`,
  история стёрта, D3; замена `pushNamedAndRemoveUntil` из home.dart:183);
  вне каркаса (страница без Router) — прежний путь через штатный
  `pushNamedAndRemoveUntil` (грабля AppNavigatorState, регресс #153) —
  покрыто тестом.

### «Группы» вместо «домена» (D7), ARB en+ru

- `domainListPageName`: Groups / **Группы** (было Domains / Близкие) + 7 пар:
  `newDomainDialogTitle` (New group / Новая группа),
  `invitationsDomainJoinTitle` (Shared group invitation / Приглашение в общую
  группу), `invitationsConfirmDomainJoinTitle` (Join a shared group? / Вход в
  общую группу?), `invitationsConfirmDomainJoinBody`,
  `notificationsAllDomains` (all groups / все группы),
  `notificationsDomainsCount` ({count} groups / {count} групп),
  `userProjectionDescription` (invite to groups / приглашать в группы).
  Внутренние id и код — без изменений.
- Мёртвые ключи удалены: `homePageName`, `lifeTimelineTitle`;
  `boardExit` → `signOutAction`. Новые ключи: `dashboardAllGroups`,
  `dashboardEmptyGroups`, `dashboardMoreMenu`, `menuNotificationRules`,
  `signOutAction`, `signOutConfirmTitle`, `signOutConfirmBody`.

### Тесты

- Новые: `test/home_dashboard_test.dart` (6: шапка+секции, тап по группе →
  `/domain/<id>`, «Все группы»/«Списки задач», пустое состояние →
  `/invitations`, шапка → профиль, меню ⋮) и `test/user_profile_signout_test.dart`
  (3: диалог+«Отмена», подтверждение → `logout()` D3, fallback без Router —
  регресс #153). Кириллица: ширина 800 + textScale 0.75 (грабли AGENTS).
- Перевешены якоря: `create_buttons_e2e_test.dart` (UUID :196 и иконки
  `task_alt` :203/:349, `group_work` :271 → Key; добавлен анти-якорь
  `find.text(repo.me.id), findsNothing` — D6), `startup_navigation_test.dart:74`
  (D6 + `findsNothing` по UUID), `home_sync_blocked_banner_test.dart:71`,
  `dialog_controller_disposal_test.dart:94`, `create_task_list_dialog_test.dart:80`,
  `deep_links_test.dart:224-230` (заRename домен-диалога D7).

## Отклонения от дизайн-дока / примечания

1. **Пустое состояние «Групп»**: подсказка заменяет строки групп, строка
   «Все группы» остаётся всегда (вход на страницу управления/создания) — в
   §2 альтернатива не оговорена явно.
2. **Имя в шапке при пустом `me.name`** (Blank user): показываем
   `userProfilePageName` вместо пустой строки — dev-сценарий, чтобы шапка не
   пустовала.
3. **`myId` после выхода в widget-тестах**: `Repository.myId` при чтении
   падает в персистентный `getUserId()` локального хранилища (контракт
   локал-фёрст, комментарий у `_resetRemoteSessions`) — в widget-тесте
   async-запись успевает выполниться и геттер возвращает прежнего
   пользователя. Тест выхода проверяет контракт делегата (стек `[login]`,
   ветки истории пусты, страница логина); `expect(myId, isNull)` корректен
   только в plain `test()` без pump (так устроен nav_shell-тест выхода).
4. **Вне объёма D7** (в тестах остались слова «домен», план перечислял ровно
   7 строк + имя страницы; эти ключи добавлены позже, в #156): RU/EN пары
   `invitationsDomainJoinHint`, `invitationsIncomingDomainJoinTitle/Body/
   BodyWithoutName`, `invitationsDomainCreated`, en `domainListEmpty`
   ("add a domain"). Предлагаю добить отдельным UX-коммитом, если нужно.

## Проверки

- `flutter analyze`: ошибок 0 (452 warnings/info — прежние: must_be_immutable
  моделей, deprecated и пр.).
- Полный `flutter test`: 884 зелёных, 1 падение — `deep_links_test.dart`
  (зашитая старая en-строка domainJoin-диалога «Join a shared domain?» —
  якорь D7, перевешен на «Join a shared group?»), файл перегнан: 13/13
  зелёных. Новых падений нет.
- Целевые файлы поштучно: home_dashboard (6), user_profile_signout (3),
  startup_navigation (1), home_sync_blocked_banner (3), dialog_controller_disposal (4),
  create_task_list_dialog (2), app_navigator_logout (7), nav_shell (11) — зелёные.
- Интеграционный `create_buttons_e2e_test.dart` (ферма) — якоря перевешены,
  локально не запускался (устройство); пути A1/A2/B не менялись.
- Farm-риски дизайн-дока (148dp хром, predictive back) — вне PR2, из PR1.
