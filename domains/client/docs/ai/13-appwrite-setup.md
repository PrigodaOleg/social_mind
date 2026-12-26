# Настройка Appwrite для RemoteStorage (`lib/remote_storage/appwrite.dart`)

## 1. Проект

- Создать проект в Appwrite (Cloud или self-hosted). Endpoint и ID проекта —
  параметры подключения:
  - `instance` (настройки пользователя `remote_storages.Appwrite.instance`) —
    endpoint проекта, например `https://cloud.appwrite.io/v1`. Только https.
  - `anon_key` (`remote_storages.Appwrite.anon_key` или
    `--dart-define=APPWRITE_PROJECT_ID`) — **ID проекта** Appwrite
    (не API-ключ: клиентский SDK авторизуется сессией пользователя,
    project ID нужен только для маршрутизации).

## 2. Аутентификация

- Email/password auth включен в консоли (Auth → Providers → Email/Password).
- Логин приложения конвертируется в email: `$login@a.aa` — тот же приём, что
  в SupabaseStorage/FirebaseStorage. Пароль выводится из секрета пользователя
  (scrypt, см. Repository).
- Сессия SDK персистентна (cookie jar в documents dir) и переживает перезапуск
  процесса; сервер запрещает вторую сессию (`user_session_already_exists`,
  401). `auth`/`createUserAndAuth` при этом удаляют активную сессию и создают
  новую: личность унаследованной сессии не доказана этим процессом (см.
  «connection/isReady»). Без этого логин после краша без logout сломан до
  перезапуска приложения.

## 3. Таблицы (TablesDB)

База: `kinnee`. Все JSON-поля хранятся **строками** (string-атрибуты), т.к.
json-атрибуты есть не во всех версиях Appwrite; декодирование — в
`AppwriteStorage._decodeJsonField`. Колонка называется **`json`**, а не `data`:
ответы строк Appwrite 2.8 **плоские** (колонки верхним уровнем рядом с `$id`),
и ключ `data` на верхнем уровне строки занят обёрткой атрибутов в моделях SDK
(`Row.fromMap`: `data: map['data'] ?? map`) — колонка с именем `data` роняет
разбор ответа (`String is not a subtype of Map<String, dynamic>`; найдено
интеграцией с реальным инстансом, шаг 46). Структуру создает идемпотентный
`test/appwrite_setup_test.dart` (управляющие REST-методы через общий
`Client.call`: в SDK 29 их нет в сервисах, а `Client.call` сам не ставит
заголовки `X-Appwrite-Project`/`x-appwrite-key` — их передают явно).

**Первичные данные меняются только аддитивно** (см. docs/ai/01-architecture.md,
«Эволюция схемы данных»); для Appwrite это значит: инстанс, развернутый по
схеме до шага 46 (колонка `data`), после апгрейда клиента молча читается
пустым (`row.data['json'] == null` → «модели нет») — setup-тест допишет
колонку `json`, но данные не перенесет. До реальных пользователей такие
инстансы пересоздаются (таблицы пустые — удалить и прогнать
`test/appwrite_setup_test.dart` заново).

| Таблица | Атрибуты | rowId |
|---|---|---|
| `models` | `json` string (JSON модели, `size >= 65536` рекомендуется) | model.id |
| `registries` | `parent_id` string, `last_idx` integer | registry.id |
| `registry_transactions` | `registry_id` string, `idx` integer, `json` string (JSON) | md5("$registryId:$idx") |
| `raw_storage` | `path` string (unique), `json` string (JSON) | md5(path) |

Составные rowId (`registry_transactions`, `raw_storage`) — md5-хеши, т.к.
rowId Appwrite ограничен `[a-zA-Z0-9-_]` и 36 символами. Хеш детерминированный
→ upsert идемпотентный.

Permissions таблиц: любой authenticated пользователь — полный доступ
(аналог пермиссивных RLS-политик Supabase в `supabase/migrations/0001_init.sql`).
Персональные политики — последующая задача.

## 4. Realtime

- Realtime включен на проекте (консоль: Realtime → включить для таблиц
  `registries`).
- `watchRegistries` подписывается на каналы
  `tablesdb.kinnee.tables.registries.rows.<id>.upsert` (+ create/update):
  сервер 2.8 при записи через `upsertRow` шлет событие именно `.upsert`.
- В payload события ожидается атрибут `last_idx` (int или string).
- Отписка (`watchRegistries.onCancel`) вызывает `RealtimeSubscription.close()`:
  снимается только своя подписка, а сокет SDK закрывает сам, когда активных
  подписок не осталось - общий сокет параллельных подписок не рвётся.

## 5. Коллизии (важно)

TablesDB **не поддерживает условный UPDATE** (аналог
`.lt('last_idx', idx)` в SupabaseStorage). Текущая реализация — optimistic:
чтение `last_idx` перед записью, коллизия если `remoteIdx >= наш`. Между
чтением и записью есть окно гонки: два параллельных писца могут оба пройти.

Строгая семантика коллизий требует серверной Appwrite Function
(`createRegistryTransaction`), которая атомарно проверяет `last_idx` и пишет
транзакцию + голову. TODO — заменить `_saveRegistryTransactionally` вызовом
функции (HTTP через `functions.createExecution`), сохранив fallback на прямой
upsert для self-hosted без функций.

## 6. Контракт транспорта и deletions

Транспорт выполняет контракт «запись подтверждена сервером или брошено
исключение» (по образцу `FirebaseStorage`): `saveItems`/`deleteItems`
возвращают количество только после ответа сервера; неготовность (нет
инициализации/авторизованной личности, таймаут 30 с, сеть, 5xx) -
`RemoteStorageUnavailable` (пачка остается в очереди синка), отказ доступа
(401/403 и типы `*_forbidden`) - `RemoteStorageWriteCollision` (откат правок);
401 под сессией, потерянной в полете, маппируется в `not-authenticated`,
а не в коллизию - откат валидных правок недопустим. Чтения (`getItem`,
`readRegistry`) различают «нет» (null) и «не удалось прочитать»
(`RemoteStorageUnavailable`): сверка реестров по ошибке чтения отменяется,
а не сбрасывает локальную копию на пустую голову.

**Deletions и tombstones.** Форма маркеров RTDB (`{id: ''}`) - артефакт его
способа хранения: RTDB не заменяет узел целиком, а пишет поля по ключам, и
удалённые ключи обязаны доноситься маркерами/NULL-записями. TablesDB хранит
модель ЦЕЛИКОМ в строке `data`, и upsert заменяет строку целиком - удалённые
ключи map-полей исчезают вместе с заменой. Писать маркеры `{id: ''}` в
нативный JSON нельзя: `fromJson` моделей принимает списки только списками, а
маркер в map-поле (`children[$key] = ''`) доехал бы до чужого устройства
«призраком» - битой ссылкой вместо значения. Поэтому deletions применяются
вычёркиванием ключей из JSON перед upsert (страховка контракта;
`AppwriteStorage._applyDeletions`).

**connection/isReady.** Собственного состояния сокета Realtime SDK 29 наружу
не отдаёт: `connection` сообщает переходы авторизации (вход/выход, первый emit
при подписке), `isReady` требует личности, доказанной в этом процессе
(`authLogin != null`) - персистентная сессия может остаться от другого
пользователя устройства. Сетевые сбои поверх сообщаются операционными
ошибками с таймаутом 30 с (`_opTimeout`).

## 7. Ограничения

- `readRawPrefix` ограничен `Query.limit(100)` - при большом количестве
  приглашений добавить пагинацию (`Query.cursorAfter`).
- `getItems` делает запрос на каждый ID (нет batch-get по набору ID в одном
  запросе) - при больших пачках переписать на `Query.equal('id', [...])`,
  если rowId моделей читаем через listRows с `$id`.
- `saveRaw(merge: true)`/`saveRawChild` - read-modify-write без атомарности:
  параллельные записи (голоса в приглашении) могут затирать друг друга.
  Строгая семантика - той же серверной Function (см. «Коллизии»).
  `saveRawChild` записывает лист в JSON ближайшей существующей записи-предка
  (путь `invitations/<id>/approvals/<voter>` дописывает `approvals.voter` в
  JSON записи `invitations/<id>` - голоса читаются вместе с приглашением,
  как в RTDB), при отсутствии предка создает родительскую запись.
- `flutter_web_auth_2` - жесткая зависимость appwrite 29 (OAuth-поток
  приложения не использует, вход email/password). Версия 5.x, которую требует
  appwrite, тянет `desktop_webview_window` с linux-реализацией под
  webkit2gtk-4.0: на CI-раннере без него падает build-linux (FindPkgConfig).
  Решение - dependency_overrides (pubspec.yaml): flutter_web_auth_2 6.1.0
  (desktop-webview вынесен в отдельный пакет) + stub-пакет из форка
  ThexXTURBOXx, пин на тег 6.1.0. При обновлении appwrite перепроверить
  совместимость версий.
