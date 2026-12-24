# Хотфикс: вход существующего пользователя валился на сборках без APPWRITE_PROJECT_ID

Дата: 24.12.2026. Ветка `fix/login-unconfigured-storage` (от свежего `origin/main`),
PR в `main` (не мержится до ревью — пользователь сквошит). Блокер для всех
остальных PR: их e2e гоняют login.

## Симптом

После влития #117 вход СУЩЕСТВУЮЩЕГО пользователя молча падает на любой сборке
без `APPWRITE_PROJECT_ID` (все CI-сборки: APK/Pages/TestFlight). «Молча» —
буквально: `login_user_existing.dart::_tryLogin` при `tryLogin == false`
делает только `print('login $userId failed')` — листа входа остаётся открытой,
без сообщения об ошибке.

## Цепочка

1. Дефолтные настройки (`User.defaultSettings`) включают Appwrite:
   `{'instance': 'https://fra.cloud.appwrite.io/v1'}`, поля `enabled` нет —
   `isRemoteStorageEnabled` считает хранилище включённым по умолчанию.
2. `tryLogin` инициализирует его: `AppwriteStorage.init()` не находит ID
   проекта (ни `remote_storages.Appwrite.anon_key`, ни dart-define
   `APPWRITE_PROJECT_ID`) и возвращает `false`.
3. `tryLogin` трактовал ЛЮБОЙ `init == false` как провал: `success = false` —
   весь логин валился, хотя Firebase-хранилище инициализируется и
   аутентифицируется успешно.

Тесты «skips storage disabled» и «unknown type skip» покрывали соседние ветки
(отключено / неизвестный тип), но не «enabled + unconfigured».

## Фикс

Различие «нет конфигурации сборки» от настоящего отказа — на уровне
транспорта, без смены сигнатуры `init`:

### F1 — `lib/remote_storage/remote_storage.dart`

Новое поле базового класса `RemoteStorage`:

```dart
bool initUnconfigured = false;
```

Смысл: последний `init` ответил `false` из-за ОТСУТСТВУЮЩЕЙ конфигурации
сборки (нет dart-define/ключа), а не из-за ошибки сети/кредов или поврежденных
настроек. Реальные транспорты сбрасывают флаг при каждом вызове `init`; имеет
смысл только сразу после ответившего `false` init. Базовая заглушка флаг не
выставляет никогда (её `false` остаётся настоящим отказом).

### F2 — `lib/remote_storage/appwrite.dart`, `lib/remote_storage/supabase.dart`

Ветка «ключ проекта не найден» помечает хранилище неконфигурированным:

- `AppwriteStorage.init`: `initUnconfigured = false` на входе; в ветке пустого
  `projectId` (нет `APPWRITE_PROJECT_ID`/`anon_key`) — `initUnconfigured = true`.
- `SupabaseStorage.init`: то же для пустого `SUPABASE_ANON_KEY` — та же ветка,
  тот же класс бага (дефолтные настройки не включают Supabase, но выбор на
  экране логина может).
- `FirebaseStorage.init`/`CloudFirestoreStorage.init` не тронуты: их `false` —
  «невалидный instance»/«нет Firebase-app» по данным настроек пользователя, это
  не «сборка без конфигурации».

### F3 — `lib/repository/repository/repository.dart`

- `tryLogin`: при `init == false` и `initUnconfigured` хранилище печатает
  «is not configured in this build - skipped», выбрасывается из сессии
  (`_remoteStorages.remove` + `dispose`) и пропускается целиком (auth и
  автосоздание учетки не вызываются) — `success` не трогается. Настоящий
  отказ (`init == false` без пометки) и исключения — как раньше:
  `success = false`, auth после неудачного init всё ещё вызывается
  («пароль нужен одинаковый»). Обход — по копии `entries.toList()`
  (мутация map во время итерации запрещена).
- `initRemoteStorages` (путь перезапуска приложения и `asyncSetMe` — он
  пересобирает хранилища ПОСЛЕ логина): та же семантика — неконфигурированное
  хранилище не остаётся в сессии, авторизация и синк через него не идут.
  Побочно это убирает шум «not initialized, auth skipped» и попытки
  `_createStorageAccount` в несуществующее хранилище при регистрации
  (`createUserRemoteStorages` идёт после `initRemoteStorages`).
- `authRemoteStorages` отдельно не менялся: неконфигурированного хранилища в
  сессии к этому моменту уже нет.

## Проверки

- `flutter analyze` — 0 ошибок (warning/info — фоновый линт-шум репозитория).
- Полный `flutter test` — **864 passed / 0 failed** (~4 skipped), с первого
  прогона (861 до юнит-тестов Supabase из доработки по ревью).
- Новый тест `repository_test.dart`
  «succeeds when a known storage is enabled but unconfigured (init returns
  false)»: Appwrite включён и настроен в настройках, двойник отвечает
  `init == false` с пометкой «нет конфигурации» — логин успешен, Appwrite не
  аутентифицируется и выброшен из сессии, Firebase-хранилище проходит логин
  как обычно. Контраст остаётся покрыт существующим тестом
  «returns false when remote storage init fails» (`init == false` БЕЗ пометки
  вали логин, как раньше).
- Юнит-тест `appwrite_storage_test.dart`: пустой project id → `init == false`
  + `initUnconfigured == true`; повторный init с валидной конфигурацией
  сбрасывает пометку; невалидный instance → `false` БЕЗ пометки.
- Юнит-тест `test/supabase_init_unconfigured_test.dart`: пустой anon key →
  пометка; невалидный instance → без пометки; re-use инстанса (пустой ключ →
  битый instance) — протухшая пометка не маскирует поврежденные настройки.

## Ревью и доработка (@reviewer, approve)

Замечание 1 (исправлено, коммит `3fff50c`): сброс `initUnconfigured` в
`SupabaseStorage.init` стоял ПОСЛЕ early-return'ов валидации instance —
контракт требует сброса на каждом пути (как в `AppwriteStorage.init`,
первой строкой). Иначе повторный init того же инстанса (сначала пустой ключ →
пометка true, затем битый instance) уносил протухшую пометку, и `tryLogin`
пропускал бы «поврежденные настройки» как «нет конфигурации» вместо
`success = false`. Сегодня в проде недостижимо (репозиторий всегда
инициализирует свежий инстанс через `storageFactory()`), но контракт
восстановлен + юнит-тест re-use сценария. Заодно исправлен устаревший
комментарий в `repository_test.dart` (Supabase не входит в дефолтные
настройки).

Замечание 2 было тем же комментарием — см. выше.

## Осталось открытым

- UI при настоящем отказе логина по-прежнему показывает только print
  (`login $userId failed`) — отдельная UX-задача, не часть хотфикса.
- `createUserRemoteStorages` (строка `success = await ...` без `&& success`)
  перезаписывает итог по последнему хранилищу — не тронуто (регистрация не
  блокируется результатом, отдельная уборка).
