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

## 3. Таблицы (TablesDB)

База: `kinnee`. Все JSON-поля хранятся **строками** (string-атрибуты), т.к.
json-атрибуты есть не во всех версиях Appwrite; декодирование — в
`AppwriteStorage._decodeJsonField`.

| Таблица | Атрибуты | rowId |
|---|---|---|
| `models` | `data` string (JSON модели, `size >= 65536` рекомендуется) | model.id |
| `registries` | `parent_id` string, `last_idx` integer | registry.id |
| `registry_transactions` | `registry_id` string, `idx` integer, `data` string (JSON) | md5("$registryId:$idx") |
| `raw_storage` | `path` string (unique), `data` string (JSON) | md5(path) |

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
  `tablesdb.kinnee.tables.registries.rows.<id>.create|update` (Channel builder).
- В payload события ожидается атрибут `last_idx` (int или string).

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

## 6. Ограничения

- `readRawPrefix` ограничен `Query.limit(100)` — при большом количестве
  приглашений добавить пагинацию (`Query.cursorAfter`).
- `getItems` делает запрос на каждый ID (нет batch-get по набору ID в одном
  запросе) — при больших пачках переписать на `Query.equal('id', [...])`,
  если rowId моделей читаем через listRows с `$id`.
