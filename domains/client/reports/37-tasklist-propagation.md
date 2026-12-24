# Шаг 37: список задач не доезжает до партнёра — подписки реестров теряли контейнеры с пустым registryId

- **Дата:** 23.12.2026
- **Ветка:** `test/tasklist-propagation`, PR в `main` (НЕ мержить — ревью пользователя)
- **Характер:** плановый шаг 37 — диагностика + локальный фикс

## Симптом

Живая пара (iPhone 8 ↔ A15, прод, 23.12): дочь создала TaskList в общем домене —
у партнёра список **не появился**; после создания задачи в нём приехали **сразу
и список, и задача**. Подозрение из плана: партнёр не дочитывает новый контейнер
по факту транзакции `children` в реестре домена.

## Репродукция

Эмуляторный тест
`test/integration/collaboration_emulator_test.dart`
«TaskList created by A in the shared domain reaches B without any task»
(два «устройства» — два Firebase-приложения, подключение B по пути
`acceptDomainInvitation`: домен + реестр читаются с remote, линк,
`updateRegistryWatches`; дальше — поллинг **локального** хранилища B без
явного чтения: доставку обеспечивает только watch доменного реестра).

- **До фикса: красный, детерминированно (3 прогона подряд).** B не получает
  TaskList и не видит его в `domain.children`; в логах ни одной ошибки
  (`Error on remote registry change`, `permission-denied`, `Sync deferred` —
  пусто), синк A подтверждает пачку сервером.
- Вывод красного прогона (кратко):

```
00:21 +2 -1: ... TaskList created by A in the shared domain reaches B without any task [E]
  Expected: not null
    Actual: <null>
  B must receive the TaskList created by A before any task exists in it (domain registry watch)
```

## Диагноз (временные TEST37-DIAG-принты, сняты перед коммитом)

1. **Конвейер watch → `onRemoteRegistryChange` работает**: подписка B на
   `registries/<rid>/lastIdx` доставляла и начальное значение, и изменения;
   эхо-подавление и чтение окна отрабатывали штатно.
2. **Пачка TaskList уходила не в тот реестр.** На прогоне с field-based
   стабом: `_getRegistries` не находил реестр домена (у экземпляра домена в
   пачке поле `registryId` пусто) и создавал **новый реестр** — транзакция
   `[domain.id, list.id]` писалась как tx0 в реестр, на который **никто не
   подписан**. У партнёра watch жил на исходном реестре домена и молчал.
3. **`updateRegistryWatches` собирал подписки только по полю модели.**
   Экземпляры контейнера без `registryId` — штатная ситуация: UI и
   `linkTo`/экспонирование пишут копии, а синк ставит id только на
   **ОТПРАВЛЯЕМЫЙ** экземпляр пачки (`syncWithRemoteStorage`). Такой домен
   молча выпадал из подписок при каждом пересоборе (логин, reconnect), и
   доставка чужих транзакций домена умирала до следующей записи самих
   пользователей в домен — тогда подписка восстанавливалась, и начальное
   `onValue`-событие привозило весь накопленный бэклог одним куском. Это и
   есть прод-симптом «появились сразу и список, и задача».

Пункт 2 — эмуляторное проявление того же корня: in-memory-стаб теста резолвил
`getRegistry(parentId:)` по полю модели, тогда как прод-Isar ищет реестр по
**строкам** (`registryBox.parentId`) и вилку в синке не даёт. Стаб приведён к
семантике Isar (зеркало `test/testing/memory_local_storage.dart`).

## Фикс

1. `lib/repository/repository/repository.dart` — `updateRegistryWatches`:
   id реестра контейнера resolve'ится теми же двумя источниками, что и в
   синке, — поле модели, а при пустом поле — локальные строки реестра по
   `parentId` (новый `_watchRegistryIdOf`; применяется к `me` и к каждому
   домену из `domainsIds`). Подписки больше не теряют контейнеры;
   маршрутизация входящих чтений (`_registryStorageKeys`) заполняется теми
   же id.
2. `test/integration/collaboration_emulator_test.dart`:
   - стаб `MemoryLocalStorage.getRegistry(parentId:)` — строки реестра прежде
     поля модели (зеркало IsarStorage);
   - тест дополнен шагами прод-механики: перезапись хранимого домена
     экземпляром с пустым `registryId` (`copyWith(registryId: '')`) +
     пересбор подписок (`stopWatchingRegistries` + `updateRegistryWatches` —
     честная имитация рестарта процесса). Без фикса этот шаг роняет тест,
     с фиксом — зелёный; контрольный шаг (задача в списке) подтверждает
     сценарий «приехало всё разом».

Не тронуто (по плану): `_resetRemoteSessions`/identity-фикс #151, правила
RTDB, экспонирование. `repository.dart` задет локально (один метод + хелпер).

## Проверка/приёмка

- Репродукция-тест: **красный до фикса** (вывод выше), **зелёный после** —
  4/4 теста collaboration-сюта; `firebase_emulator_test` (10/10) и
  `rules_access_emulator_test` (10/10) — зелёные.
- `flutter analyze` — 0 error (410 info/warning — существующий базлайн).
- Полный `flutter test` — без новых падений.

## Осталось (вне шага)

- Остальные in-memory-стабы с field-based `getRegistry(parentId:)`
  (`test/integration/firebase_emulator_test.dart`, `test/collaboration_test.dart`,
  `test/repository_test.dart`, `integration_test/auth_e2e_test.dart`,
  `test/e2e/auth_e2e_scenarios.dart`) приведены не были — их сценарии не
  задевают пустые поля реестров контейнеров (полный `flutter test` зелёный);
  привести к зеркалу при следующем касании.
- Соседний PR #154 по `repository.dart` — при мерже возможен конфликт в
  `updateRegistryWatches` (его ветка не трогает этот метод, но файл общий).
