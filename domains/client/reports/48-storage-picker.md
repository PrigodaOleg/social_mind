# Шаг 48 — Пикер «дома» v1 (выбор хранилища на экране входа)

Статус: **реализация v1 по принятым решениям шага 40** (файл `40-default-storages.md`, раздел «Решения» + ответы в `reports/40-default-storages.md`). Ветка `feat/storage-picker-v1` от свежего `origin/main` (e2ab23e, #166). **PR #169 открыт и привязан, CI зелёный (run 51665978873), не мержится до ревью пользователя.**

Скоуп (от пользователя): (1) выбор «дома» на экране входа — RTDB по умолчанию, Firestore в пикере нет, Appwrite/Supabase показываются недействующими с подписью «после строгих правил и проверки из РФ»; (2) пуши при не-RTDB «доме» выключены в v1 с подписью в пикере; (3) конфиги — dart-define Appwrite/Supabase по образцу #164, graceful skip не сломан; (4) тесты по образцу login_storage_toggle / unknown-type.

## Что сделано

### 1. Каталог «дома» и виринг (`lib/repository/repository/repository.dart`)

Только виринг (территория), протокол синка не тронут:

- `HomeStorageInfo` — строка каталога: `type`, `offered` (можно выбрать «домом» в v1), `pushes` (релей читает бэкенд).
- `Repository.homeStorageCatalog` — порядок показа: RTDB (offered, pushes), Appwrite (недействующий, без пушей), Supabase (недействующий, без пушей). Firestore в каталоге нет (D9).
- `Repository.defaultHomeStorageType` = `FirebaseRealtimeDatabase`; `homeDefaultInstances` — дефолтные инстансы offered-типов (RTDB → `closers-cd24f`).
- `homeStorageChoices` — каталог ∩ `knownRemoteStorages`: сборки с усечённым набором фабрик (тесты, e2e-харнесс) показывают усечённый каталог — тот же приём, что у `knownRemoteStorageTypes`.
- `Repository.applyHomeStorage(user, homeType)` (D1–D2): `User.storageKey` = «дом», в `remote_storages` остаётся только он — учётка создаётся и авторизуется только в «доме» (обход настроек в `createUserRemoteStorages`/`tryLogin` без изменений).
- `Repository.selectLoginHomeStorage(userId, homeType)` (D8): выбор на экране входа существующего пользователя — запись создаётся при отсутствии (с дефолтным инстансом), сохранённый инстанс не перезаписывается, `enabled = true`, хранилище подключается к текущей сессии логина. Персистится существующим механизмом (`asyncSetMe` → `saveLoginSettings`) — «устройство помнит выбор». Неизвестный тип — отказ (образец unknown-type). Легаси-записи прочих типов не трогаются (D5).

### 2. Дефолт настроек (`lib/repository/models/user.dart`)

`User.defaultSettings()` — только RTDB `closers-cd24f`. Инстанс коллаборатора Appwrite (`fra.cloud.appwrite.io`) из дефолта убран — находка Н2 шага 40 (новый пользователь больше не получает запись на чужом проекте в настройках). Транспорты читают свои ключи из dart-define по образцу #164: `APPWRITE_PROJECT_ID` (appwrite.dart), `SUPABASE_ANON_KEY` (supabase.dart); без конфигурации сборки хранилище выбрасывается из сессии с `initUnconfigured` — graceful skip не сломан (тест «known storage is enabled but unconfigured» в `repository_test.dart` зелёный).

### 3. Пикер (`lib/ui/widgets/home_storage_picker.dart`, новый)

`HomeStoragePicker` — радиосписок каталога: offered-типы выбираются (в v1 только RTDB), не-offered показываются с погашенным радио, подписью «пока не включено — после строгих правил и проверки доступности из РФ» (D10) и пометкой «без push-уведомлений» (D11). Отображаемые имена (Firebase/Appwrite/Supabase) — ARB; тип вне каталога (тестовые фабрики) — показывается ключом. Снять выбранный «дом» нельзя (D4) — повторный тап идемпотентен. Экспортирован в `lib/ui/ui.dart`.

### 4. Экраны входа

- `login_user_create.dart`: чекбоксы «какие хранилища подключить» и форма добавления (тип/Instance/Anon key) заменены пикером «дома». Выбор применяется к модели сразу (`applyHomeStorage` в `_ensureUser`/`_selectHome`).
- `login_user_existing.dart`: чекбоксы per-storage (toggle/удаление) и форма добавления заменены пикером. Текущий «дом» = первый включённый offered-тип сохранённых настроек; отключённый «дом» показывается невыбранным, тап включает (`selectLoginHomeStorage`).
- `login.dart`: Blank user получает явный «дом» (`applyHomeStorage`, RTDB) — как и всё новое, D1.
- Форма «добавить своё хранилище» с экранов входа убрана (в v1 нечего добавлять: offered-тип один, инстанс фиксированный). Методы репозитория `addLoginRemoteStorage`/`removeLoginRemoteStorage`/`setLoginRemoteStorageEnabled` оставлены — вернутся с шагом включения не-RTDB типов (D7).

### 5. Пуши (`lib/notifications/push_notification_service.dart`)

Гейт в `initOnLogin` (пункт 2 скоупа): при `me.storageKey` не-RTDB и непустом — выход без инициализации провайдеров и без регистрации reconnect-слушателя; покрывает оба вызова (старт приложения `App.locateUser` и экран логина). Легаси с пустым `storageKey` — поведение прежнее (D5). Подпись в пикере — «без push-уведомлений» на не-RTDB строках.

### 6. ARB en+ru

Новые: `loginHomeStorageLabel`, `loginHomeStorageHint`, `loginStorageNameFirebase`, `loginStorageNameAppwrite`, `loginStorageNameSupabase`, `loginStorageNotOffered`, `loginStorageNoPushes`. Удалены (usage ушёл с чекбоксами): `loginAddStorageHintText`, `loginStorageDisabled`. `flutter gen-l10n` перегенерировал `app_localizations*`.

## Территория и запреты — соблюдены

- Тронуты: экраны логина и ветки, `knownRemoteStorages`-виринг (каталог+2 метода), ARB, пуш-гейт (пункт 2 скоупа).
- НЕ тронуты: `repository.dart` сверх виринга (маршрутизация/синк/сверка — без изменений; резолвер D3 — не в v1), транспорты `appwrite.dart`/`supabase.dart`/`cloud_firestore.dart`/`firebase_realtime_database.dart`, правила RTDB/Firestore/RLS, CI.

## Тесты

- `test/storage_home_picker_test.dart` (новый, по образцу `login_storage_toggle_test.dart`, заменяет его):
  - создание: дефолт RTDB выбран; каталог Firebase/Appwrite/Supabase; Firestore нет; недействующие строки с подписями D10/D11 не выбираются; `applyHomeStorage` применился к модели (storageKey + только RTDB в remote_storages);
  - вход существующего: отключённый «дом» невыбран → тап включает (настройки/сессия/сохранённый инстанс); повторный тап не снимает (D4);
  - легаси: неизвестный тип и известный не-offered (CloudFirestore) не показываются, записи не трогаются (D5);
  - `selectLoginHomeStorage` с неизвестным типом — отказ (unknown-type);
  - `applyHomeStorage` вычищает прочие записи из remote_storages.
- `test/login_push_init_test.dart` + кейс: `initOnLogin` при не-RTDB «доме» завершается, не касаясь провайдеров.
- Прогон: `flutter gen-l10n` → `flutter analyze` → `flutter test` — см. CI/ниже.

## Что сознательно осталось за v1 (следующие шаги)

- Резолвер «дома» `homeStorage` вместо девяти фолбэков и код `home-unavailable` (D3), миграция/перенос (D4 целиком), статусы хранилищ в профиле (наблюдаемость) — следующий PR плана шага 40.
- Включение Appwrite/Supabase в пикере (PR 6 плана): строгие правила + ферма из РФ + публичные dart-defines (`APPWRITE_ENDPOINT`, `SUPABASE_URL`) и конфиг в воркфлоу.
- Приглашения между разными «домами» — шаг 11 (D12 честно не обещаем: в v1 у нового пользователя одно хранилище).

## Замечания ревью (@reviewer, вердикт approve, без blocker/should-fix) и их обработка

- **nit 1** (`addLoginRemoteStorage`/`removeLoginRemoteStorage` без вызывающих): оставлены сознательно — вернутся с шагом включения не-RTDB типов (D7), что задокументировано в отчёте. `@Deprecated` не ставился, чтобы не плодить шум перед возвращением в строй.
- **nit 2+3** (легаси с включённым не-offered типом): **исправлены** — `_currentHome` фильтрует по `offered` (такой легаси видит «ничего не выбрано», а не выбор на погашенной строке), а подпись недействующей строки показывает сохранённый инстанс, если запись реально включена (честно: она подключена синком, просто «домом» в v1 не выбирается). Добавлен тест «legacy with only non-offered storage enabled».
- **nit 4** (deprecated `RadioListTile.groupValue`/`onChanged`, info-линт): оставлено в стиле репозитория (уровень существующих infos), переход на `RadioGroup` — при будущем рефакторинге.
- **nit 5** (`assert` в `applyHomeStorage` исчезает в release): принято как есть — в v1 вызовы только с константой из UI.

## Верификация

- Локально: `flutter gen-l10n` ok; `flutter analyze` — 0 errors (519 infos — легаси проекта, по изменённым файлам чисто); `flutter test` — **967 passed, 0 failed** (~4 skipped). Три итерации: первая поймала типизацию фидеров (`RadioListTile` vs `RadioListTile<String>` в `byType`), вторая — типизацию фикстур настроек (`Map<String, Object>` литералов против `Map<String, dynamic>` прод-ветки; артефакт фикстуры, не прод-путь), третья — зелёная.
- Ревью: @reviewer approve; замечания nit 2–3 исправлены (5845868), остальные задокументированы (см. выше).
- CI PR #169 (run 51665978873, HEAD 5845868): **полностью зелёный** — build, build-linux, build-windows, e2e-android, e2e-linux, e2e-web, supabase-tests, firebase-rules-compat ✅; build-ios/e2e-ios-simulator (отключены) и deploy-rules (не мерж) — skipped, норма. PR не мержится до ревью пользователя (правило «мерж — только зелёный CI + ревью»).
