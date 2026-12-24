# Отчёты — индекс

| Дата | Отчёт | Тип |
|------|-------|-----|
| 24.12.2026 | [44-login-unconfigured-hotfix.md](44-login-unconfigured-hotfix.md) — P0-хотфикс: после #117 вход существующего пользователя валил на сборках без APPWRITE_PROJECT_ID (дефолтные настройки включают Appwrite, init false = провал всего логина); фикс — RemoteStorage.initUnconfigured, «нет конфигурации сборки» = skip без вали логина (tryLogin + initRemoteStorages), Appwrite и Supabase помечают ветку отсутствующего ключа | внеочередной хотфикс |
| 23.12.2026 | [37-tasklist-propagation.md](37-tasklist-propagation.md) — шаг 37: список задач не доезжает до партнёра; подписки реестров теряли контейнеры с пустым registryId (updateRegistryWatches — resolve по строкам реестра), стаб collaboration-сюта приведён к семантике Isar | шаг роадмапа: диагноз + фикс |
| 23.12.2026 | [39-domainjoin-copy.md](39-domainjoin-copy.md) — UX шаг 39: карточка domainJoin во «Входящих» переформулирована как вход в общий домен (заголовок + имя домена + кто создал + «не новое знакомство»), новые l10n-ключи en+ru, тесты, PR #156 | шаг 39 |
| 23.12.2026 | [36-notification-task-highlight.md](36-notification-task-highlight.md) — тап по уведомлению: точный переход на задачу с подсветкой тайла (taskListId в интенте, honest-пустое состояние при несинхронизированном списке), PR #158 | шаг роадмапа |
| 23.12.2026 | [hotfix-logout-appnavigator.md](hotfix-logout-appnavigator.md) — краш логаута: AppNavigator не переопределял штатный pushNamedAndRemoveUntil (null-check в `_routeNamed`, pages: без onGenerateRoute); фикс — replaceNavigationStack, PR #153 | внеочередной хотфикс |
| 23.12.2026 | [hotfix-relogin-idle-wake.md](hotfix-relogin-idle-wake.md) — транспорт не оживает после выхода → входа: SDK закрывает соединение за простой (connection_idle), goOnline его не снимает; фикс — проба-чтение .info/connected в goOnline + кик wakeRemoteStorages после логина | внеочередной хотфикс |
