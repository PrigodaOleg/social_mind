# Хотфикс: транспорт не оживает после выхода → входа (без перезапуска)

Дата: 23.12.2026. Ветка `fix/relogin-idle-wake`, PR в `main` (не мержится до ревью).
План: разбор @debugger; диагноз — SDK закрывает RTDB-соединение за простой
(`interrupt connection_idle`, ~60 с без слушателей и записей). `goOnline()` SDK
снимает только `repo_interrupt` (приложение `goOffline` не зовёт), соединение
после idle-закрытия не восстанавливает, а событие `.info/connected` само не
приходит: транспорт навсегда остаётся `isConnected == false`, синк — в
`offline` до перезапуска приложения. Быстрый e2e «5x логаут/логин» дыру не
видит: SDK не успевает закрыть соединение.

## Что изменено

### F1 — `lib/remote_storage/firebase_realtime_database.dart`

`goOnline()` (строки 280–301): после `FirebaseDatabase.instanceFor(app:
app).goOnline()` добавлена проба-чтение, будящая соединение:

```dart
unawaited(
  database.child('.info/connected').get().then(
    (_) {},
    onError: (Object e) {
      print('FirebaseStorage: reconnect probe failed: $e');
    },
  ),
);
```

`get()` сам будит соединение (doIdleCheck → resume); путь rule-free и
анонимный, ответ не важен. Doc-комментарий метода переведён с «форс реконнекта
SDK» на «кик соединения». Identity-фикс #151 не затронут: проба — анонимное
чтение rule-free пути, `_authLogin`/`isReady`/`_ensureWritable` не касаются.

### F2 — `lib/repository/repository/repository.dart`

- Конец `authRemoteStorages` (строка 2154): после `await
  updateRegistryWatches()` добавлен `wakeRemoteStorages()` — после логина кик
  (goOnline+проба) + сверка + синк. Раньше соединение, закрытое SDK за время
  между сессиями, никто не будил.
- Конец `createUserRemoteStorages` (строка 2571): `requestRegistryReconcile()`
  заменён на `wakeRemoteStorages()` — сверка внутри него (строки 291–295:
  кик + `requestRegistryReconcile()` + `postponeSync(5)`), замена правомерна
  по плану @debugger.
- Комментарий секции «# Соединение с удаленными хранилищами» дополнен:
  событие соединения не придёт само, если SDK закрыл соединение в простой —
  будит кик (goOnline + проба), который вызывают `wakeRemoteStorages` (логин,
  системные сигналы) и офлайн-ретрай.

### F3 — мелочи

- `initRemoteStorages` (строки ~2092–2100) и `tryLogin` (строки ~2780–2786):
  заменяемые инстансы транспортов освобождаются сразу
  (`_connectionSubscriptions.remove(previous)?.cancel()` + `dispose()`).
  Раньше прежние инстансы с подписками `.info/connected` жили до ближайшего
  цикла синка; `dispose()` идемпотентен (removeWhere в `_watchConnections`
  может освободить повторно — безвредно).
- `AGENTS.md`: описание `RemoteStorage.goOnline` — не «форс реконнекта SDK»:
  goOnline SDK снимает только `repo_interrupt`, idle-закрытое соединение будит
  проба-чтение в том же `goOnline`.

## Тесты

1. `test/firebase_realtime_database_test.dart:407` — `goOnline probes
   .info/connected to wake an idle-closed connection`: `debugConnected=false →
   goOnline() →` в `mockDb.log` есть `queryGet '.info/connected'`. До фикса
   красный. **ok** (файл целиком: `All tests passed!`, 54 теста).
2. `test/repository_test.dart:2375` — группа `Re-login without restart`:
   фейковый SDK-стейт (`_FakeSdkState`, connected/sessionLogin/watchCalls
   общие на экземпляры; фабрика отдаёт новый экземпляр на логин; `init()`
   отдаёт текущее connected первым событием; `goOnline` при `!connected`
   ставит true и эмитит; `saveItems` без соединения —
   `RemoteStorageUnavailable('offline')`). Сценарий: вход (watches==1) →
   `myId=null` (дождаться signOut) → `sdk.idleTimeout()` → `asyncSetMe(me)` →
   все isReady, инстансы пересозданы и прежние disposed → watches==2 →
   `saveModel` → синк: `outgoingChanges` пуст, `syncActivity` idle, модель в
   fake-remote. До фикса падает на isReady. **ok**.
3. E2E idle-relogin (~65 с реального idle): сценарий `relogin after idle
   (65s) revives the transport` — `test/e2e/auth_e2e_scenarios.dart:287`
   (web-раннер) и `integration_test/auth_e2e_test.dart:393` (нативный
   раннер). После logout — пауза 65 с, затем `tryLogin`+`asyncSetMe`, поллинг
   `isReady` до 10 с, `saveModel`, поллинг `getItem` в remote до 20 с.
   Существующий тест «5x логаут/логин» не тронут. `RegisterTest` расширен
   параметром `timeout` (сценарий ~95 с, дефолт flutter_test — 30 с).
   Прогон — в CI (`e2e-android` и web-эмуляторные джобы), локально требует
   харнесса эмуляторов.

Сопутствующее обновление теста: `Repository network wake...` (repository_test,
строки ~1661–1668) — счётчик `goOnlineCalls` сбрасывается после `r.init()`:
логин теперь сам кикает незасоединённые транспорты (часть фикса F2), тест
проверяет именно системный сигнал.

Дефensive-фикс в `repository.dart` (строки 236–242, 249–251, 528–532,
2923, 2978): `late Timer _sync` → `Timer? _sync` с `?.` на чтениях
(`postponeSync`, immediate-ветки `saveModel`/`saveModels`). Мотивация:
`wakeRemoteStorages` после логина зовёт `postponeSync`, а тесты
(navigation_synthetic_test, не менялся в этой ветке) эмулируют состояние
«после init» ручным `late = false` без init — прежнее чтение
неинициализированного `_sync` падало LateInitializationError (стек: 294 →
246 → 2154). Вариант «настоящий init() в тесте» отвергнут: периодический
таймер синка нарушает инвариант pending-таймеров flutter_test (dispose у
Repository нет по дизайну — живёт весь запуск). В проде `late == false`
⇔ `_sync` задан, поведение не меняется.

## Результаты проверок

- `flutter analyze` — в тронутых файлах lib/ ошибок и варнингов нет (только
  info). 4 варнинга в `test/firebase_realtime_database_test.dart`
  (150/156/275: `override_on_non_overriding_member`, `dead_code`) —
  предсуществующие на `main` (13 issues до и после правок), CI analyze не
  гоняет.
- `flutter test test/firebase_realtime_database_test.dart` — `All tests
  passed!` (54).
- `flutter test test/repository_test.dart` — `All tests passed!` (105),
  включая новую группу `Re-login without restart`.
- Полный `flutter test` — `+803 ~4: All tests passed!` (4 skipped — штатные;
  ~24 мин на машине разработки), падающих нет.
- E2E idle-relogin — прогон в CI PR (джобы e2e-android и эмуляторные сьюты).## Грабли

- Замена `requestRegistryReconcile()` на `wakeRemoteStorages()` в
  `createUserRemoteStorages` правомерна только потому, что wake уже содержит
  сверку; если wake когда-нибудь разъедут — вернуть голую сверку рядом.
- Проба в `goOnline` безусловна (не только при `!isConnected`): `_connected`
  может быть устаревшим (`null`/`true`) при фактически закрытом соединении.
- `wakeRemoteStorages` зовёт `postponeSync`; чтение `_sync` сделано
  null-safe (`Timer? _sync`): тесты с ручным `late = false` без init тихо
  расходятся, прод не меняется (`late == false` ⇔ таймер жив).
- Тест «network wake» держал инвариант «init не кикает» — фикс ломает его
  легитимно: теперь кикает логин.
