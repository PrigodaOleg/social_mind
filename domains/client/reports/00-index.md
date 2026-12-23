# Отчёты — индекс

| Дата | Отчёт | Тип |
|------|-------|-----|
| 23.12.2026 | [36-notification-task-highlight.md](36-notification-task-highlight.md) — тап по уведомлению: точный переход на задачу с подсветкой тайла (taskListId в интенте, honest-пустое состояние при несинхронизированном списке), PR #158 | шаг роадмапа |
| 23.12.2026 | [35-uncomplete-notification.md](35-uncomplete-notification.md) — шаг 35: уведомление при снятии выполнения задачи — пуш-канал task_completed с текстом «задача снова в работе» (kind переиспользован) + переходное событие task_uncompleted во входящем интерпретаторе (диф по базе lastTaskCompletion), шаг roadmap | шаг roadmap 35 |
| 23.12.2026 | [hotfix-logout-appnavigator.md](hotfix-logout-appnavigator.md) — краш логаута: AppNavigator не переопределял штатный pushNamedAndRemoveUntil (null-check в `_routeNamed`, pages: без onGenerateRoute); фикс — replaceNavigationStack, PR #153 | внеочередной хотфикс |
| 23.12.2026 | [hotfix-relogin-idle-wake.md](hotfix-relogin-idle-wake.md) — транспорт не оживает после выхода → входа: SDK закрывает соединение за простой (connection_idle), goOnline его не снимает; фикс — проба-чтение .info/connected в goOnline + кик wakeRemoteStorages после логина | внеочередной хотфикс |
