# Отчёты — индекс

| Дата | Отчёт | Тип |
|------|-------|-----|
| 24.12.2026 | [32-summary.md](32-summary.md) — шаг 32-PR2: «Сводка» вместо «Доски» (шапка профиль+⋮, секции «Группы»/«Списки задач», меню ⋮), «Выйти» в профиль с диалогом (ID и секрет), серый UUID убран (D6), «Группы» в 8 пользовательских строках (D7), якоря тестов на Key+семантику, PR шага 32 | шаг 32 (PR2) |
| 24.12.2026 | [41-transport-contract-pass.md](41-transport-contract-pass.md) — контракт-пасс Supabase/Firestore по образцу Appwrite (#117): запись «подтверждено или исключение», чтения null≠ошибка, isReady/connection/authLogin, deletions, коллизии (условный UPDATE / runTransaction), saveRawChild, тесты 35+31 на подставных SDK | шаг 41 |
| 23.12.2026 | [37-tasklist-propagation.md](37-tasklist-propagation.md) — шаг 37: список задач не доезжает до партнёра; подписки реестров теряли контейнеры с пустым registryId (updateRegistryWatches — resolve по строкам реестра), стаб collaboration-сюта приведён к семантике Isar | шаг роадмапа: диагноз + фикс |
| 23.12.2026 | [39-domainjoin-copy.md](39-domainjoin-copy.md) — UX шаг 39: карточка domainJoin во «Входящих» переформулирована как вход в общий домен (заголовок + имя домена + кто создал + «не новое знакомство»), новые l10n-ключи en+ru, тесты, PR #156 | шаг 39 |
| 23.12.2026 | [36-notification-task-highlight.md](36-notification-task-highlight.md) — тап по уведомлению: точный переход на задачу с подсветкой тайла (taskListId в интенте, honest-пустое состояние при несинхронизированном списке), PR #158 | шаг роадмапа |
| 23.12.2026 | [hotfix-logout-appnavigator.md](hotfix-logout-appnavigator.md) — краш логаута: AppNavigator не переопределял штатный pushNamedAndRemoveUntil (null-check в `_routeNamed`, pages: без onGenerateRoute); фикс — replaceNavigationStack, PR #153 | внеочередной хотфикс |
| 23.12.2026 | [hotfix-relogin-idle-wake.md](hotfix-relogin-idle-wake.md) — транспорт не оживает после выхода → входа: SDK закрывает соединение за простой (connection_idle), goOnline его не снимает; фикс — проба-чтение .info/connected в goOnline + кик wakeRemoteStorages после логина | внеочередной хотфикс |
