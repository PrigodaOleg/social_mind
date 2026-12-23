# Отчёты — индекс

| Дата | Отчёт | Тип |
|------|-------|-----|
| 23.12.2026 | [hotfix-logout-appnavigator.md](hotfix-logout-appnavigator.md) — краш логаута: AppNavigator не переопределял штатный pushNamedAndRemoveUntil (null-check в `_routeNamed`, pages: без onGenerateRoute); фикс — replaceNavigationStack, PR #153 | внеочередной хотфикс |
| 23.12.2026 | [hotfix-relogin-idle-wake.md](hotfix-relogin-idle-wake.md) — транспорт не оживает после выхода → входа: SDK закрывает соединение за простой (connection_idle), goOnline его не снимает; фикс — проба-чтение .info/connected в goOnline + кик wakeRemoteStorages после логина | внеочередной хотфикс |
