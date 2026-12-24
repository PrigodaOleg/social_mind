# Шаг 41 — контракт-пасс транспортов Supabase и Firestore (по образцу Appwrite, #117)

Дата: 24.12.2026. Ветка `fix/transport-contract-supabase-firestore`, PR в main (не мержится до ревью и зелёного CI).

## Что сделано

`SupabaseStorage` (`lib/remote_storage/supabase.dart`) и `CloudFirestoreStorage`
(`lib/remote_storage/cloud_firestore.dart`) доведены до контракта транспорта
по эталону `AppwriteStorage` (#117) и гейтам `FirebaseStorage`. Территория —
только два транспорта (+их тесты, +дока); `repository.dart`,
`firebase_realtime_database.dart`, `appwrite.dart`, правила RTDB и релей не
трогались.

### 1. Контракт записи («подтверждено сервером или исключение»)

- `saveItems`/`deleteItems` возвращают `items.length` только после ответа
  сервера. Главный антипаттерн #117 (вернуть `items.length` после
  catch+print) убран: **любой** отказ теперь — типизированное исключение.
- Неготовность (не инициализировано, нет личности, таймаут 30 с `_opTimeout`,
  сеть, 5xx) → `RemoteStorageUnavailable` — пачка остаётся в очереди синка.
- Отказ доступа (Supabase: RLS `42501`; Firestore: `permission-denied` /
  `unauthenticated`) → `RemoteStorageWriteCollision` — откат правок.
- `_ensureWritable` перед каждой записью: сессия, потерянная в полёте,
  маппится в `not-authenticated` (пачка ждёт авторизации), а не в коллизию —
  откат валидных правок недопустим (урок ревью #117).
- Чтения различают «нет» (null) и «не удалось прочитать»
  (`RemoteStorageUnavailable`): раньше `getItem`/`getItems` глотали сетевые
  ошибки и возвращали null/{} — это выглядело как «удалено на сервере»
  (класс бага «синк умирает молча», #126). Ошибка чтения роняет чтение
  хранилища целиком — репозиторий перечитает объекты следующим циклом.

### 2. isReady / connection / authLogin

- Личность доказана в этом процессе (`auth()`/`createUserAndAuth()`):
  `_authLogin` + `_authenticated`; `isReady = isConnected && isAuthenticated
  && _authLogin != null`. Персистентная сессия SDK, оставшаяся от другого
  пользователя устройства, к записи и сверке реестров не допускается
  (prod-инцидент POCO/P20 17.12.2026).
- `signOut` снимает личность ДО запроса к серверу (после этого записи
  недопустимы независимо от ответа), SDK-выход — best effort.
- `connection` — `Stream<bool>.multi` с первым emit текущего состояния
  (обычный broadcast терял первое значение — урок `FirebaseStorage.connection`).
- `goOnline` — кик + проба-чтение: Supabase — `realtime.connect()` (@internal,
  штатный путь переоткрытия сокета) + GET-проба; Firestore —
  `enableNetwork()` + GET-проба. Ответ пробы не важен, ошибки глотаются.

### 3. Deletions (tombstones map-полей)

Форма маркеров RTDB (`{id: ''}`) в нативный JSON не пишется: обе модели
хранят модель целиком (jsonb/документ) и upsert/set заменяет его целиком —
deletions применяются вычёркиванием ключей из JSON перед записью
(`_applyDeletions`, форма из `repository._buildMapDeletions`). Тесты
фиксируют: «призрак»-маркер не доезжает до `fromJson` чужого устройства.

### 4. Коллизии головы реестра (честная оценка)

- **Supabase** — условный UPDATE есть и он атомарен (row-level UPDATE в
  Postgres линеаризован): upsert головы БЕЗ `last_idx` (только FK),
  затем `UPDATE ... WHERE last_idx < наш` — 0 строк = коллизия. Окно гонки
  «два писца прошли проверку» закрыто, лучше optimistic-чтения Appwrite.
  Остаётся окно падения процесса между сдвигом головы и записью транзакции —
  документировано (то же, что у Appwrite между шагами 1 и 2). Также чинится
  `.keys.last` → `registry.lastTransactionIndex` (max, с null-guard): Isar
  может отдать map в любом порядке.
- **Firestore** — `runTransaction` (чтение lastIdx + обе записи атомарны,
  SDK ретраит contention): окна гонки нет вовсе. Плюс внешний таймаут 30 с:
  офлайн SDK ставит запись в локальный кеш и не завершает Future до возврата
  сети — без таймаута цикл синка повис (класс «синк умирает молча»); кеш
  уедет сам, повторная запись идемпотентна (те же id документов).

### 5. Raw-записи (приглашения, голоса)

`saveRawChild` реализован для обоих транспортов по appwrite-паттерну:
лист дописывается в JSON ближайшей записи-предка (`invitations/<id>`), а не
в отдельную строку, которую читатель приглашения не увидит. Merge —
read-modify-write с отменой записи при отказе чтения (слияние в пустоту
стерло бы соседние ключи). У Supabase найден и починен **prod-баг границы
префикса**: `readRawPrefix` использовал верхнюю границу `prefix + '\u0000'`,
а NUL — минимальный символ, любая строка с префиксом длиннее самого префикса
границу пересекает → в реальном Postgres возвращалась пустота. Граница —
`prefix + '\uf8ff'`, как у Appwrite/Firestore.

## Тесты

- `test/supabase_transport_test.dart` (новый, 35 тестов) — фейковый
  `http.Client`: `SupabaseClient` ведёт через него весь трафик (REST и auth),
  builders и разбор ошибок SDK остаются настоящими. Мини-PostgREST
  (eq/in/gte/lt/order/limit) + mini-GoTrue. Слюда граблей: `response.request`
  обязателен (`postgrest._parseResponse` читает `request!`); заголовок
  `x-supabase-api-version: 2024-01-01` — иначе gotrue берёт код ошибки из
  легаси-поля `error_code` и типизация кредов ломается; `retryEnabled: false`
  (дефолт true, 503 ретраится и съедает одноразовую ошибку); flowType
  `implicit` — signUp при pkce требует asyncStorage.
- `test/cloud_firestore_storage_test.dart` (новый, 31 тест) — подставной
  `FirebaseFirestorePlatform` (PlatformInterface) + `TestFirebaseAuthPlatform`
  по пиджон-мокам `firebase_realtime_database_test.dart`. Грабли: обёртка
  `FirebaseFirestore` в cloud_firestore кешируется по имени приложения
  навсегда (app.registerService не регистрируется) — мок одна платформа,
  состояние сбрасывается в setUp; у `CollectionReferencePlatform` параметры
  запроса — пустая карта, app-facing orderBy/where читают `parameters`
  ('where'/'orderBy') — фейк заполняет дефолтной формой.
- Живая схема/RLS Supabase — прежняя джоба `supabase-tests`
  (`test/supabase_storage_test.dart`, не тронут).
- `flutter analyze` по изменённым файлам — чисто (error/warning нет).
- Полный `flutter test` — без новых падений (см. финал отчёта).

## Документация

- `AGENTS.md` «Синк и профиль»: строка «`CloudFirestoreStorage`/`SupabaseStorage` — todo»
  заменена на сводку по реализациям (условный UPDATE / runTransaction).
- `docs/ai/08-supabase-setup.md`: новый раздел «Контракт транспорта и
  коллизии» (по образцу раздела 5–6 appwrite-дока).

## Осталось

- Supabase-транспорт не подключен к прод-настройке per-user RLS (политики
  пермиссивные — отдельный шаг, см. `docs/ai/08-supabase-setup.md`).
- `readRegistries` обоих транспортов по-прежнему глотает ошибки отдельных
  реестров (как у Appwrite) — сверка реестров читает адресно через
  `readRegistry` и отменяется по ошибке; поведение сохранено сознательно.
