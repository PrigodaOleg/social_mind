# Архитектура: слои, зависимости, поток данных

## Слои и их файлы

- **UI** — `lib/ui/pages/*.dart`, `lib/ui/widgets/*.dart`, `lib/ui/navigation.dart`, экспортируется через `lib/ui/ui.dart`.
- **State (BLoC)** — `lib/state/task_list/task_list.dart`, `lib/state/domain_list/domain_list.dart`, `lib/state/contact_list/contact_list.dart`, экспортируются через `lib/state/state.dart`.
- **Repository (координация)** — `lib/repository/repository/repository.dart` (класс `Repository`).
- **Capture (захват мысли, шаг 16)** — `lib/capture/*` (`thought_capture.dart` — контроллер, `audio_capture_service.dart` — `record`, `wav_header.dart` — RIFF, `capture_audio_store_*.dart` — IO/web/память условным импортом, `thought_recovery.dart`, `thought_pipeline.dart` — контракт стадий шагов 17/18, `capture_metrics.dart`, `thought_player.dart` — `just_audio`). Слой над Repository, UI не знает про него деталей.
- **Mesh (p2p, шаг 51)** — движок `lib/repository/mesh/` (`MeshStorage`, линк, протокол, крипто — не знают ни репозитория, ни типов его данных), интеграция `lib/repository/repository/mesh_sync.dart` (`MeshSync`). Канал доставки конвертов между своими устройствами рядом с remote-транспортами: `remote_storage` и mesh друг друга не знают, repository знает оба. Направления: `mesh → models` (фабрики парсинга — только в `mesh_sync`), `repository → mesh`, `ui → repository.mesh` (страница настроек).
- **Models (данные)** — `lib/repository/models/models.dart` (`Model`), `user.dart` (`User`), `domain.dart` (`Domain`), `task.dart` (`Task`), `registry.dart` (`Registry`, `Transaction`).
- **LocalStorage** — `lib/local_storage/local_storage.dart` (абстракция `LocalStorage`), реализация `lib/local_storage/isar/isar_storage.dart` (`IsarStorage`).
- **RemoteStorage** — `lib/remote_storage/remote_storage.dart` (абстракция `RemoteStorage`), реализация `lib/remote_storage/firebase_realtime_database.dart` (`FirebaseStorage`).
- **Navigation model** — `lib/repository/navigation/navigation_stack.dart` (`NavStackEntry`).

## Направление зависимостей (импорты)

- `lib/ui/pages/*.dart` импортирует `package:kinnee/state/state.dart` и `package:kinnee/repository/repository.dart` — пример: `lib/ui/pages/task_list.dart:3-7`.
- `lib/state/task_list/task_list.dart` импортирует `package:kinnee/repository/repository.dart` (`bloc` + `Repository`) — `lib/state/task_list/task_list.dart:1-3`.
- `lib/state/contact_list/contact_list.dart` импортирует `package:kinnee/repository/repository.dart` — `lib/state/contact_list/contact_list.dart:2`.
- `lib/repository/repository/repository.dart` импортирует `package:kinnee/local_storage/local_storage.dart` и `package:kinnee/remote_storage/remote_storage.dart` — `lib/repository/repository/repository.dart:6-7`.
- `lib/local_storage/local_storage.dart` импортирует `package:kinnee/repository/models/models.dart` — `lib/local_storage/local_storage.dart:6`.
- `lib/remote_storage/remote_storage.dart` импортирует `package:kinnee/repository/models/models.dart` — `lib/remote_storage/remote_storage.dart:3`.
- `lib/repository/models/models.dart` импортирует `package:kinnee/repository/repository/repository.dart` (обратная зависимость модели → `Repository.instance`) — `lib/repository/models/models.dart:6`.
- `Model.linkTo`/`Model.linkFrom`/`Model.unlinkFrom` вызывают `Repository.instance.saveModels(...)` / `Repository.instance.deleteModel(...)` — `lib/repository/models/models.dart:122-153`.

UI не импортирует `local_storage`/`remote_storage` напрямую ни в одном файле `lib/ui/pages/*.dart` — доступ к данным всегда идёт через объект `Repository`, переданный в конструктор страницы (например `TaskListPage(this.repository, ...)` — `lib/ui/pages/task_list.dart:15-21`).

## Границы ответственности

### UI (`lib/ui/`)
- Строит виджеты и оборачивает страницу в `BlocProvider`, создавая нужный BLoC: `TaskListBloc(repository: repository, parentId: id ?? repository.myId ?? '')` — `lib/ui/pages/task_list.dart:27-28`.
- Отправляет события в BLoC через `context.read<TaskListBloc>().add(...)` / `BlocProvider.of<TaskListBloc>(context).add(...)` — `lib/ui/pages/task_list.dart:66-71, 74-79`.
- Рендерит `state` через `BlocBuilder<TaskListBloc, TaskListState>` — `lib/ui/pages/task_list.dart:46-47`.
- Прямой вызов модели из UI без BLoC также встречается: `domain.linkTo(Task(originatorId: repository.me.id))` в `lib/ui/pages/domain_content.dart:57`, и прямое чтение `repository.getModel<Domain>(id!)` в `lib/ui/pages/domain_content.dart:23`.
- Роутинг между страницами — `Navigator.of(context).pushNamed(...)`, обрабатывается `AppRouterDelegate` (`lib/ui/navigation.dart:62-179`), таблица маршрутов задаётся в `lib/app.dart:56-63`.

### State / BLoC (`lib/state/`)
- Каждый BLoC хранит ссылку на `Repository`, переданную через конструктор: `TaskListBloc({required this.repository, required this.parentId})` — `lib/state/task_list/task_list.dart:7-10`.
- Обрабатывает события (`on<TaskEvent>`) и вызывает методы `Repository` для чтения/записи: `repository.getModel<Model>(parentId)`, `repository.getModels<Task>(parent.ids<Task>())` — `lib/state/task_list/task_list.dart:27-29`; `await repository.saveModel(changedTask)` — `lib/state/task_list/task_list.dart:50`.
- `ContactListBloc` подписывается на изменения через `_repo.addSyncListener(...)` в `_onStateInit` и снимает подписку в `close()` через `_repo.removeSyncListener(listenerId)` — `lib/state/contact_list/contact_list.dart:22-27, 35-54`.
- Эмитит новое `State` через `emit(state.copyWith(...))`, например `emit(state.copyWith(tasks: () => tasks..addAll(...)))` — `lib/state/task_list/task_list.dart:31`.

### Repository (`lib/repository/repository/repository.dart`)
- Единая точка входа для UI/BLoC к данным: хранит `_localStorage` (`LocalStorage`) и `_remoteStorages` (`Map<String, RemoteStorage>`) — `lib/repository/repository/repository.dart:110-115`.
- `Repository.init()` инициализирует локальное хранилище, затем при известном `myId` — удалённые хранилища и запускает периодическую синхронизацию через `Timer` (`_sync = Timer(_delayedSync); _sync.start();`) — `lib/repository/repository/repository.dart:145-156`.
- Чтение модели: `getModel<T>(modelId, subscriberId)` читает из `_localStorage.getItem(id: modelId)`, регистрирует подписчика через `subscribeToSync(...)` — `lib/repository/repository/repository.dart:406-414`.
- Запись модели: `saveModel(model, subscriberId)` сохраняет в `_localStorage.storeItem(model)`, ставит модель в очередь `outgoingChanges`, откладывает синхронизацию через `_sync.postpone()` — `lib/repository/repository/repository.dart:396-404`.
- Синхронизация выполняется в `_delayedSync()`: отправка удалений (`_deleteFromAllRemoteStorages`), отправка изменений (`syncWithRemoteStorage`), подтягивание изменений по подпискам (`_remoteStorages.values.first.getItems(idsToSync)`) — `lib/repository/repository/repository.dart:269-350`.
- Конфликты слияния разрешаются в `syncWithRemoteStorage` через реестры (`Registry`) и `_rebaseTransaction`/`_rebaseModel` — `lib/repository/repository/repository.dart:566-634, 728-811`.
- `Repository.instance` — статический синглтон, устанавливаемый в конце `init()` (`instance = this;`), используется моделями для `linkTo`/`linkFrom` без явной передачи репозитория — `lib/repository/repository/repository.dart:90, 154`, `lib/repository/models/models.dart:128, 139, 150-151`.

### LocalStorage (`lib/local_storage/`)
- Интерфейс `LocalStorage` определяет контракт (`init`, `getItem`, `storeItem`, `storeItems`, `deleteItem`, `getRegistry`, `getUserId`/`setUserId`, `getOpItem`/`storeOpItem`, историю очереди) — `lib/local_storage/local_storage.dart:9-58`.
- Активная реализация — `IsarStorage` (`lib/local_storage/isar/isar_storage.dart:90-...`), использует коллекции Isar `ModelBox`, `OperationalBox`, `RegistryBox`, `HistoryQueueHeadIdx`, `HistoryQueueTailIdx` — `lib/local_storage/isar/isar_storage.dart:22-88`.
- `IsarStorage.init()` открывает БД через `Isar.open(schemas: [...], directory: dir, engine: engine)` — `lib/local_storage/isar/isar_storage.dart:106-115`.
- Модели сериализуются в JSON и хранятся как строка в `ModelBox.modelData`/`OperationalBox.data` (`jsonEncode(item)` при записи, `jsonDecode(serializedItem)` при чтении) — `lib/local_storage/isar/isar_storage.dart:157-179`.
- Альтернативная реализация `HiveStorage` существует в `lib/local_storage/hive/hive_storage.dart`, но не подключена (`export` закомментирован в `lib/local_storage/local_storage.dart:3`), поэтому не участвует в текущем потоке данных.

### RemoteStorage (`lib/remote_storage/`)
- Интерфейс `RemoteStorage` определяет контракт (`init`, `createUserAndAuth`, `auth`, `getItem`, `getItems`, `saveItems`, `deleteItems`, `readRegistry`/`readRegistries`) — `lib/remote_storage/remote_storage.dart:18-57`.
- Реализация `FirebaseStorage` использует `firebase_database` (`DatabaseReference`) и `firebase_auth` — `lib/remote_storage/firebase_realtime_database.dart:1-21`.
- `FirebaseStorage.init(instance)` подключается к нужному именованному приложению Firebase: `app = Firebase.app(instance); database = FirebaseDatabase.instanceFor(app: app).ref();` — `lib/remote_storage/firebase_realtime_database.dart:16-20`.
- `Repository` регистрирует известные удалённые хранилища по строковому ключу в `knownRemoteStorages = {'FirebaseRealtimeDatabase': () => FirebaseStorage()}` — `lib/repository/repository/repository.dart:141-143`, и выбирает их из настроек пользователя `me.settings.getDeep('remote_storages', ...)` — `lib/repository/repository/repository.dart:159`.

### Models (`lib/repository/models/`)
- `Model` — общий базовый класс (`sealed class Model extends Equatable`) с полями `id`, `title`, `description`, `location`, `children`, `parents`, `sync` — `lib/repository/models/models.dart:39-93`.
- `Model.toJson()`/`Model.fromJson()` формируют/разбирают сериализованное представление, используемое всеми хранилищами — `lib/repository/models/models.dart:53-59, 95-103`.
- Конкретные модели — `Task` (`lib/repository/models/task.dart:6`), `Domain` (`lib/repository/models/domain.dart:6`), `User` (`lib/repository/models/user.dart:6`), `Registry`/`Transaction` (`lib/repository/models/registry.dart:26`).
- Оба интерфейса хранилищ (`LocalStorage.models`, `RemoteStorage.models`) держат одинаковую таблицу `{'Domain': Domain.fromJson, 'User': User.fromJson, 'Task': Task.fromJson}` для десериализации по полю `type` — `lib/local_storage/local_storage.dart:12-16`, `lib/remote_storage/remote_storage.dart:21-25`.

## Поток данных: чтение (открытие `TaskListPage`)

1. `AppRouterDelegate.build` создаёт страницу через `Function.apply(_routes[route.path], [repository], ...)`, передавая единый экземпляр `Repository` — `lib/ui/navigation.dart:98-111`, `AppRouterDelegate.repository = Repository()` — `lib/ui/navigation.dart:85`.
2. `TaskListPage.build` создаёт `TaskListBloc(repository: repository, parentId: ...)` в `BlocProvider` — `lib/ui/pages/task_list.dart:27-28`.
3. `TaskListView.build` добавляет событие `TaskListStateInitRequested()` — `lib/ui/pages/task_list.dart:44-45`.
4. `TaskListBloc._onStateInit` вызывает `repository.getModel<Model>(parentId)` и `repository.getModels<Task>(parent.ids<Task>())` — `lib/state/task_list/task_list.dart:26-29`.
5. `Repository.getModel`/`getModels` читают из `_localStorage.getItem`/`getItems` (`IsarStorage`) — `lib/repository/repository/repository.dart:406-414, 422-431`.
6. `IsarStorage` десериализует `ModelBox.modelData` через `models[type](json)` в конкретный `Task`/`Domain`/`User` — соответствует таблице `models` в `lib/local_storage/local_storage.dart:12-16`.
7. `TaskListBloc` эмитит `TaskListState(tasks: ...)`, `BlocBuilder` в `TaskListView` перерисовывает список `TaskListTile` — `lib/ui/pages/task_list.dart:46-90`, `lib/ui/widgets/task_list_tile.dart:3-15`.

## Поток данных: запись (отметка задачи выполненной)

1. `TaskListTile.onValueChanged` вызывается из UI, страница добавляет событие `TaskCompletionRequested(task: task, isComplited: ...)` в BLoC — `lib/ui/pages/task_list.dart:65-72`.
2. `TaskListBloc._onComplited` строит `changedTask = event.task.copyWith(isCompleted: event.isComplited)` и вызывает `await repository.saveModel(changedTask)` — `lib/state/task_list/task_list.dart:42-51`.
3. `Repository.saveModel` пишет модель в `_localStorage.storeItem(model)`, ставит её в `outgoingChanges`, вызывает `_sync.postpone()` — `lib/repository/repository/repository.dart:396-404`.
4. Таймер `_sync` (класс `Timer` в `lib/repository/repository/repository.dart:33-79`) по истечении периода вызывает `_delayedSync()`.
5. `_delayedSync()` вызывает `syncWithRemoteStorage(...)` с накопленными `outgoingChanges`, которая формирует транзакции реестра (`_generateTransactions`/`_getRegistries`) и вызывает `_saveToAllRemoteStorages(remoteUpdates, ...)` — `lib/repository/repository/repository.dart:329-336, 566-634`.
6. `_saveToAllRemoteStorages` вызывает `rStorage.value.saveItems({...items, ...registries})` для каждого зарегистрированного `RemoteStorage`, то есть `FirebaseStorage.saveItems(...)` — `lib/repository/repository/repository.dart:532-539`.
7. После успешной отправки локальный `Registry` обновляется (`localRegistries = remoteRegistries`) и изменения сохраняются локально повторно — `lib/repository/repository/repository.dart:619-623`.

## Поток данных: обратная синхронизация (входящие изменения)

1. Подписка на конкретную модель регистрируется через `Repository.subscribeToSync(modelId, subscriberId)`, вызываемую из `getModel`/`getModels`/`saveModel` — `lib/repository/repository/repository.dart:362-369, 411, 427`.
2. `_delayedSync()` для всех `id` из `incomingSyncIds`, не синхронизированных в этом цикле, вызывает `_remoteStorages.values.first.getItems(idsToSync)` и сохраняет их в `_localStorage.storeItems(syncedModels)` — `lib/repository/repository/repository.dart:338-346`.
3. Для каждого такого `id` вызывается `_findAndCallListeners(id)`, который читает свежую модель через `_remoteStorages.values.first.getItem(id: id)` и вызывает подписанные `syncListeners[subscriberId]?.call(id, model)` — `lib/repository/repository/repository.dart:352-360`.
4. `ContactListBloc` — пример подписчика: его callback в `addSyncListener` при получении `Contact` добавляет событие `ContactListContactsSynced` в себя — `lib/state/contact_list/contact_list.dart`.
5. Обработчик события (`_onContactsSynced`) обновляет `ContactListState` и тем самым триггерит перерисовку `BlocBuilder<ContactListBloc, ContactListState>` в `lib/ui/pages/contact_list.dart`.

## Принцип local-first

- Локальное хранилище (Isar, `IsarStorage`) — источник истины. Приоритет всегда у данных на устройстве пользователя, удалённые хранилища — вторичная копия.
- Все операции записи моделей — сначала только в локальное хранилище (`Repository.saveModel` → `_localStorage.storeItem`, `lib/repository/repository/repository.dart:396-404`). Для вызывающего (UI/BLoC) запись быстрая и фактически синхронная.
- Обмен с удалёнными хранилищами — только в фоне, из слоя repository:
  - по таймеру (`Timer`/`_delayedSync`), который перезапускается при каждом новом изменении через `_sync.postpone()` — намеренно: не синхронизировать незавершённые изменения (`lib/repository/repository/repository.dart:33-79, 403`);
  - по событию соединения транспорта (`RemoteStorage.connection`, у `FirebaseStorage` — `.info/connected`): после возврата сети репозиторий повторяет отложенную авторизацию, запрашивает сверку реестров и будит синхронизацию — сам таймер одноразовый;
  - по подпискам на изменения реестров (`getItems`/`subscribeToSync`, входящие изменения — см. поток обратной синхронизации выше).
- **Контракт транспорта**: запись подтверждена сервером или брошено типизированное исключение. `RemoteStorage.saveItems`/`deleteItems` возвращают число только при подтверждении; иначе — `RemoteStorageUnavailable` (нет сети, аккаунта, инициализации; сетевая ошибка) — пачка остаётся в очереди до следующего цикла, или `RemoteStorageWriteCollision` (отказ правил авторизованному клиенту) — откат правок. `FirebaseStorage` вызывает запись только при `isReady` (соединение + авторизация): completion SDK не является ответом сервера. Перед отправкой цикл сверяет локальные реестры с удалёнными (контейнер без реестра на сервере или с неподтверждённой головой ставится в очередь заново).
- **Окно истории и частичная отправка (шаг 57)**: очередь истории — двухслотовая по модели (`base` — строка H, база ребейза; `pend` — H+1, состояние окна; актуальная копия — 0). Полное окно закрывает `clearHistoryQueueHead()` (все модели разом, H += 1); частичное — `confirmHistoryQueueHead(ids пачки)` (pend → base только для перечисленных, строки прочих моделей и индекс головы не трогаются). При замке схемы хранилища отправляемые кластеры уходят частичным окном (`syncWithRemoteStorage(..., partial: true)`), залоченные остаются в очереди со свежей базой; откат (denied/merge) восстанавливает только модели пачки; подтверждённые удаления снимают свои строки окна. Инварианты I1–I11 — дизайн 57 (`reports/57-partial-send-isolation-design.md`), реализации обязаны зеркалиться в стабах с очередью (`test/testing/memory_local_storage.dart`).
- **Готовность транспорта — по-хранилищно**: несколько удалённых хранилищ независимы — неготовое (нет сети или аккаунта) не останавливает ни входящее чтение, ни подписки реестров исправных. Входящее чтение возвращает `RemoteRead {items, answered, failed}`: объект помечается синхронизированным только когда его маршрутизированное хранилище ответило; объекты неготовых хранилищ остаются запрошенными и дочитываются ближайшим циклом после готовности (событие соединения будит синк). Подписки реестров ставятся по каждому готовому хранилищу со своим набором id. Общий затвор «все готовы» остался только у сверки реестров — ей нужно отличать «реестра нет» от «читать не удалось» (`Repository._getFromAllRemoteStorages`/`_watchRegistries`/`_storagesReady`).
- **Сигнал о блокировке синхронизации**: единственная причина отложенного цикла, которая не проходит сама, — нет аккаунта при живом соединении (`not-authenticated`, неверный секрет). Репозиторий сообщает её слушателям `addSyncBlockedListener` один раз при переходе (`Repository._reportSyncBlock`/`_setSyncBlocked` — повторные отложенные циклы не спамят), `null` — после цикла, подтверждённого сервером. Офлайн и серверные коды блокировкой не считаются. UI — `HomePage` (`lib/ui/pages/home.dart`): MaterialBanner через `ScaffoldMessenger`, закрытие действует до следующей блокировки; сеть UI не ждёт — это подписчик репозитория.
- UI никогда не должен ожидать сетевых операций: переходы между экранами, кнопки и bloc-события не должны await'ить сетевые вызовы (`initRemoteStorages`, `createUserRemoteStorages`, `authRemoteStorages`, `syncWithRemoteStorage` и т.п.). Данные отображаются те, что есть локально; приехавшие из облака — по колбекам sync-слушателей (`addSyncListener`) или событиям BLoC (`ModelsChangedEvent`).
- Реестры/транзакции/rebase (`Registry`, `Transaction`, `_rebaseTransaction`/`_rebaseModel`) — механизм разрешения конфликтов при фоновом обмене; бизнес-логика о них знать не должна.
- Пример нарушения (не повторять): `await` сетевой инициализации до `pushReplacementNamed` в логине — зависание UI на несколько секунд до открытия следующего экрана.

## Эволюция схемы данных

Данные живут в локальном Isar на каждом устройстве и передаются между устройствами через удалённое хранилище (прода-RTDB, чужие RTDB-инстансы); в перспективе — p2p-передача без удалённых хранилищ. У Isar нет встроенных миграций, версии клиентов сосуществуют. Принцип и стратегия (решено 16.12.2026):

- **Модели в Isar — единственная точка истины.** Удалённое хранилище — только транспорт. Локальные данные нельзя терять никогда; сброс локальной базы с «пересинхронизацией» недопустим — пересинхронизировать не из чего. Данные пользователя нужно уметь передавать между его устройствами для сохранности. На web локальные данные пропадают: накопленное за время работы бережно сохраняют и передают в Isar на телефоне (временная мера — удалённое хранилище).
- **Между версиями приложения данные совместимы или мигрированы на устройстве.** Миграции выполняет само устройство над своими данными — упорядоченные, идемпотентные преобразования JSON-документов при первом запуске новой версии; транспорт и сервер данные никогда не переписывают. Механизм (реализован): `runDataMigrations` (`lib/local_storage/migrations.dart`) вызывается в `Repository.init()` сразу после открытия локального хранилища, до сети и таймера синка; журнал применённых версий — строка `schema.data_migrations` в OperationalBox (через штатные `getOperational`/`setOperational` — схема Isar и интерфейсы не меняются); «нет журнала — нет миграций»; список `kDataMigrations` — версии строго с 1 без дыр, `kCurrentDataVersion` — последняя; упавшая миграция останавливает прогон на своей версии, старт приложения продолжается. Контракт миграции: меняются только локальные данные; документы синхронизируемых моделей не переписываются, пока не все писатели хранилища на новой форме; производные пересобирает сверка.
- **Первичные данные меняются только аддитивно.** JSON в хранилище — протокол: новое поле необязательно и имеет умолчание; новый тип модели старый клиент пропускает (фабрика возвращает null). Правила RTDB выкатываются раньше клиента, когда меняется доступ или конверт (деплой правил — мержем в `main`); добавление нового типа модели правил не касается вовсе (см. «Правила доступа ≠ схема» ниже). Переименование, удаление или смена смысла поля — ломающее изменение: нужна миграция на устройстве, при которой старые устройства того же пользователя ещё пишут старую форму, а новые читают обе.
- **Схема коробок Isar — замороженный контейнер.** Данные моделей — JSON-документы в универсальных коробках (`ModelBox.modelData`, реестры, очередь истории, per-user настройки и секреты); эволюция моделей схему Isar не трогает. Схему коробок без нужды не менять: у Isar нет миграций, старая база не открывается новой схемой (на web, где под Isar IndexedDB, — падением `no such index`; вне web хранилище не открывается). Если схема всё же меняется — только аддитивно, с проверкой открытия базы предыдущей версии; на web документы переносят до пересоздания базы, ничего не теряя. Сегодня на web базу при смене схемы просто удаляют с перезагрузкой страницы — это дыра, закрыть.
- **Производные данные не мигрируют — их пересобирают.** Копии экспонирования (профили, статусы, «Занят»), индексы и кэши выводятся из оригиналов. Расхождение чинит идемпотентная сверка (`Exposition.reconcile()` при старте приложения и на входе в таймлайн), а не разовый перенос. Отсутствие оригинала на устройстве — не удаление: копию убирают только явное удаление, отзыв или истёкший срок действия.
- **Чужое хранилище со своими правилами.** Клиент не может его обновить, поэтому видит его версию и не пишет в несовместимое — но локальная работа и локальные данные от этого не страдают. Сегодня симптом несовместимости — «сохранилось, но не видно»; закрыть.
- **Проверка совместимости — сценариями.** Для каждого изменения моделей, правил или транспортов — сценарий в `tool/check_rules_backward_compatibility.py`: старая форма записи проходит новые правила и наоборот.
- **Правила доступа ≠ схема (шаг 22, «конверт без типов»).** Правила RTDB кодируют доступ и форму конверта, а не схему типов: единственное имя типа модели в правилах — `'User'` (граница владения — модель пользователя пишет только владелец, прежний и новый `type`); сторож — `test/firebase_rules_test.dart` («правила не называют имён типов, кроме 'User'»). Правила выкатываются раньше клиента — когда меняется доступ или форма конверта; новый тип модели правил не касается вовсе. Форма конверта: `id == $mid`, `type` — непустая строка до 64 символов, класс контейнер/ребёнок — по `registryId`, обратные ссылки — по четырём замороженным link-картам (`children`/`domainsIds`/`tasks`/`contactList`). Тип существующей модели неизменяем в одной записи (иначе — «ретайп-в-скрытие»: чужую модель уводят в тип, который устройства владельца пропускают); единственное исключение — владелец заменяет на своём uid сквот (чужую не-User модель, записанную до его регистрации) своей User-моделью. Оговорка (T6): удаление + пересоздание тем же id другим типом правила пропускают (`!data.exists()` + stale-бэклинк) — барьер мягкий, закрывается серверной частью. Что требует деплоя правил: новый класс доступа, новая link-карта, изменение конверта или протокола реестров, потолок маркера схемы. Что не требует: новый тип модели, новое необязательное поле, новый `jsonListPaths`. Известные ограничения фиксирует матрица (`*_known_limitation`): чужой пишет и удаляет не-User модели в любом кластере, delete+recreate другим типом, сквот пути uid.
- **Манифест иерархии — клиентский.** Пара «тип родителя → тип ребёнка» проверяется не сервером, а клиентом: `kAllowedParentTypes` (`lib/repository/models/hierarchy.dart`) + debug-assert в `Model.link` + полнота по фикстурам (`test/hierarchy_manifest_test.dart`, фикстуры — `test/testing/model_samples.dart`). Новый тип модели = класс + фабрика + `jsonListPaths` + фикстура + строка манифеста — ни правки правил, ни матрицы, ни деплоя; `kStorageProtocolVersion` новый тип не поднимает никогда (ломающего изменения контракта нет). Старый клиент тип пропускает; пропущенное дочитывается одноразовым проходом при смене версии приложения (`_refetchSkippedModels`, #213 — см. «Первичные данные меняются только аддитивно»).
- **Исключение до первых настоящих пользователей.** Пока у приложения нет настоящих пользователей, при ломающих изменениях тестовые устройства и данные прода очищаются вручную. Очистка прода без очистки локальных данных бессмысленна: локальная база — истина и зальёт старый мир обратно при первой синхронизации. С появлением первого пользователя исключение закрывается.
- **Что предстоит построить** (не реализовано): передача данных между устройствами пользователя (зашифрованный экспорт и импорт); выгрузка накопленного из web в Isar телефона.
- **Детали реализации** — раннер миграций (журнал, контракт), одноразовый дочитывающий проход `_refetchSkippedModels`, замок схемы хранилища (шаг 10), перенос Isar-схемы на web — `docs/ai/15-sync-gotchas.md`, «Схема данных: миграции, замок схемы, эволюция».

## Экспонирование

- Пользователь делится с доменами **маскированными копиями** своих моделей: только подмножество полей, которое он готов показать. Экспонироваться может любая его модель, не только статусы.
- **Инвариант: одна модель — один кластер — одна политика доступа.** Оригиналы (`User`-модель, статусы, личные задачи и события) лежат только в приватном кластере владельца. То, что владелец показывает домену, лежит ОТДЕЛЬНЫМИ моделями в кластере домена (`Domain.children`) и приходит соучастникам обычным синком. Отсюда: доступ к кластеру домена = доступ ко всем его моделям, по-полевых проверок в правилах не нужно.
- Что лежит в каждом общем домене, где я участник (личные домены не экспонируются — в них, кроме меня, никого нет):

  | Копия | Модель | Что видно | Что скрыто |
  |---|---|---|---|
  | Профиль участника | `MemberProfile` | имя, имя и фамилия | остальная `User`-модель: списки, контакты, настройки |
  | Статус | `FatigueState`, `MoodState`, `SleepState`, `HungerState`, `LifePhaseState` | показатели, период | `title`, `description` |
  | «Занят» личной задачи или события | `Task`, `TimelineEvent` | период, длительность подготовки и восстановления, категория | название, описание, исполнитель, сроки, факт завершения (`isCompleted` копии всегда false), гео и маршрут, политика оповещений |

- Дело без времени (бэклог) копии «Занят» не получает: на таймлайне его нечем занять; копия появляется при постановке на время и снимается при уходе в бэклог. Горизонт «Занят» — от месяца назад до года вперёд. Срок действия копии ставит автор (`Schedulable.copyExpiresAt`, по умолчанию конец дела плюс месяц): просроченную копию убирает сам автор, а если не убрал — сборщик мусора у администратора домена (`originatorId`); читатели просроченную копию не показывают.
- Личный домен (`Domain.isPersonal`) не экспонируется. До шага 16 флаг в `lib/` никто не ставил (задел); с шага 16 его ставит личный домен пользователя — «Личное» (`Repository.ensurePersonalDomain()`, `lib/repository/repository/personal_domain.dart`), в котором живут контейнеры личных моделей: `ThoughtInbox` («Неразобранные мысли», шаг 16) и обычные списки задач. Дела из него по-прежнему видны партнёрам только маской «Занят».
- Задачи и события, **созданные в общем домене**, целиком видны его участникам — копий для них нет. Если оригинал переехал из личного кластера в общий домен, прежние копии «Занят» удаляются.
- Статус расшаривается выборочно: `ContextStateNode.sharedDomainIds` — домены, выбранные переключателем на таймлайне. Профиль и «Занят» уходят во все общие домены без переключателя.
- Механизм — `Exposition` (`lib/repository/repository/exposition.dart`), точка входа `Repository.exposition`:
  - после сохранения оригинала (`saveModel`/`saveModels`/`deleteModel`) — микрозадачей; ошибка экспонирования пишется в лог (`Exposition: ... failed`) и не роняет сохранение оригинала;
  - сверкой `reconcile()` при старте приложения и на входе в таймлайн (идемпотентна) — восстанавливает отсутствующие копии (профиль; «Занят» для личных дел со временем) и убирает копии, которые точно больше не показываются: отозванный статус, дело, переставшее быть личным или вышедшее за горизонт, истёкший срок. Отсутствие оригинала на устройстве — не удаление, такую копию сверка не трогает. Производные данные не мигрируют, их пересобирает сверка (см. «Эволюцию схемы данных»); параллельные сверки не пишут одно и то же.
- Id копии детерминированный (`Exposition.copyId` — uuid v5 от пары «оригинал@домен»), поэтому повторное экспонирование обновляет копию, а не плодит новую. Обёртки — `profileId`/`stateCopyId`/`busyCopyId`; случайные id копиям не давать. Копия ссылается на оригинал через `sourceId` (`ContextStateNode.sourceId`, `Schedulable.sourceId`, признак `isExpositionCopy`).
- Синхронизация односторонняя: оригинал → копии. Отзыв расшаривания и удаление оригинала удаляют копию; обратной связи нет — копия производная.
- Чужая `User`-модель приватна: код UI читает другого участника только как карточку `Exposition.profileCard(repo, domainId, userId)` — своя модель целиком, чужая как `id` + имя из `MemberProfile.toUserCard()`, `null`, пока профиль не приехал. Симптом чтения: пустые имена в пикере исполнителя и на нитях группы.
- Копия «Занят» — не событие: пуш-инты (`PushIntentPublisher`) и локальные уведомления (`event_interpreter.dart`) её пропускают. Новый обработчик `Task`/`TimelineEvent` (интерпретатор пушей, уведомления) обязан делать так же.
- Транспорт: `sharedDomainIds` — list-поле, объявлено в `ContextStateNode.jsonListPaths` (перечень для нормализации транспорт берёт у фабрики моделей, `ModelFactory`); пара `Domain → MemberProfile` объявлена в манифесте `kAllowedParentTypes` и матрице доступа (тогда — ещё и в таблице правил RTDB, упразднённой шагом 22: правила типов больше не перечисляют).
- Осталось по приватности (по порядку): 1) метки реестра в транспорте — каждая модель несёт `registryId` своего кластера (из `parents` его не вывести); 2) полные правила доступа RTDB вместо открытого корня (корень закрывается 31.12.2026): `User`-кластер и реестры приватны, кластер домена — участникам и наблюдателям.

Грабли синка и копий (переехало из AGENTS.md §3, дословно):

- Копии пишутся ТОЛЬКО для своих оригиналов;
  чужие приходят синком и не трогаются.
- Копию в домен пишем только НОВЫМ экземпляром домена (`Domain.copyWith()`), никогда не
  правя экземпляр, полученный из хранилища: он может уже стоять в очереди на отправку
  (in-memory хранилища эмуляторных тестов отдают тот же объект), и синк, сработавший
  между правкой и постановкой ребёнка в очередь, унесёт ссылку на ребёнка без ребёнка —
  правило `children/$chid` отвергает батч, синк уходит в бесконечный retry.
- Отправляемый в remote экземпляр контейнера (Domain/User) обязан нести непустой
  `registryId`: правила отвергают и пустую строку, и отсутствие. Синк ставит id на
  экземпляр из очереди сам — ПОСЛЕ `_buildTransactions`, по `parentId` реестра
  (`Repository.syncWithRemoteStorage`); до этого он присваивал id только экземпляру из
  хранилища, и новый экземпляр (копия через `copyWith`, ребёнок в очереди раньше
  родителя) уезжал пустым. Не придумывать id реестра вне синка: пустой реестр Isar не
  хранит (`Exposition._withRegistry` только подставляет уже известный id).
- Известный контейнеру `registryId` синк переиспользует (`Repository._knownRegistryOf`: строк
  реестра локально ещё нет, а реестр на сервере есть - новым реестром получилась бы вторая
  цепочка), КРОМЕ id, которые сверка реестров (`_reconcileRegistries`) только что признала
  отсутствующими на сервере (`_registriesMissingOnServer`): тем - новый реестр, это контракт
  сверки. Локально эти два состояния неотличимы (строк реестра нет в обоих).
- Отладка отклонённых батчей: `saveItems error (permission-denied)` не говорит, какой путь
  отвергнут; временный зонд в `FirebaseStorage.saveItems` (состав `items` и дамп
  `updates`) показывает виновника за один прогон.
- Ошибка экспонирования пишется в лог строками `Exposition: ...` (сбрасывает отпечаток
  сверки, чтобы следующая прошла по всем делам) и не роняет
  сохранение оригинала. «Копия не появилась» — смотреть `exposition.dart`; unit-тесты
  механизма — `test/exposition_test.dart`.

## Захват мысли (шаг 16): личный домен и контейнеры

- **Мысль — обычная модель общего конвейера** (`RawThought`, `saveModels`, реестр домена, синк между устройствами; писать мимо слоя синка запрещено). Личное — МЕСТОМ ХРАНЕНИЯ: мысль лежит в контейнере `ThoughtInbox` («Неразобранные мысли») личного домена `Domain.isPersonal: true`. Примесей `Schedulable`/`ContextStateNode` нет — экспонирование и пуш-инты мысль не видят (сторож `test/capture_privacy_test`); в правилах RTDB имена типов не появляются (шаг 22), новый тип — только клиент.
- **Личный домен** — обычный домен с `isPersonal: true`, участник — владелец; создаётся при первом захвате одной пачкой [домен, контейнер, мысль?, me] — `Repository.ensurePersonalDomain()` (`personal_domain.dart`, part repository.dart; `personalDomain()` выбирает существующий детерминированно по id). Контейнер — `ThoughtInbox.idFor(domainId)` (uuid v5, как `Exposition.copyId`) — один и тот же на всех устройствах. Личный домен не приглашается (`inviteToDomain` — StateError, D19).
- **Иерархия домена**: `Domain → ThoughtInbox → RawThought` (через `children`, манифест `kAllowedParentTypes`: `'ThoughtInbox': ['Domain']`, `'RawThought': ['ThoughtInbox']`). Рядом в «Личном» живут обычные `TaskList`. Маршрутизация синка поднимается по `parents` до домена без правок (`Repository._getParent`).
- **Аудио — не модель**: логический путь `thoughts/<id>.wav` + метаданные (факт — из WAV-заголовка, `WavHeader.parse/fixSizes` — починка недописанного при краше). Файл/blob — только на устройстве записи (web — реестр blob, эфемерно до перезагрузки); у прочих устройств «Исходник недоступен» — производное UI, документ они не правят. Маркеры ветвления — скалярный список строк `kind:atMs` (`jsonListPaths: ['markers']`; транспорт пишет списки только строками).
- **Машина состояний**: голос `recording → raw_audio → transcribed → classified → scheduled|archived` (+ `failed`); текст — сразу `transcribed`. Прерывание = финализировать (`endReason`: call/background/crash/limit/error/lost); `ThoughtRecovery.run()` на старте чинит `recording`-строки устройства записи (краш события не даёт). Владение полями (конвейер/пользователь/захват) — в `docs/ai/16-capture.md`; поля не пересекаются — полевой ребейз неразрешимых скаляров не даёт.
- **Конвейер шагов 17/18** — контракт `ThoughtStage`/`ThoughtPipeline` (`lib/capture/thought_pipeline.dart`): стадия декларирует статус-источник и переводит копию мысли дальше; состояния — ValueListenable (амбиентный сигнал, docs/ai/11).
- **Метрика «тап → commit»** — `CaptureMetrics` (лог `CaptureMetrics:` + Timeline-событие; цель < 200 мс). Содержание мысли в логах запрещено (только id/длительность/причина).
- **Приватность**: чтение `RawThought` по id любым аккаунтом — известное ограничение до релиза (release-gate RG1: класс доступа «только владелец» или шифрованный/локальный домен шага 23; критерий — мысли не читаемы по id никем, кроме владельца).

## Mesh (p2p, шаг 51): посадка в repository

Переехало дословно из AGENTS.md §3 «Тесты» (ужатие 02.01.2027, карта переезда — `reports/agents-compression-map.md`).

Дизайн — `reports/51-mesh-storage-design.md` (D1–D12, раздел 10); движок — PR #186
+ #200, посадка — PR 3. Слои: `lib/repository/mesh/` (линк, протокол, крипто,
`MeshStorage` — НЕ знает моделей и `remote_storage`) и
`lib/repository/repository/mesh_sync.dart` (`MeshSync(this._repo)` по образцу
Exposition — вся интеграция).

- **Mesh — канал доставки конвертов, НЕ `RemoteStorage`**: вне `_remoteStorages`
  (D9), `_remotesConnected`/`_storagesReady`/`syncBlockedCode`/индикатор синка
  mesh не меняет. «Облако подтверждает, mesh ускоряет» (D4): локальные
  транзакции mesh не строит, очередь и сверка облака не трогаются.
- **«Доставлено пиром» ≠ «подтверждено»** (D3): ACK mesh — только про приём
  конверта; метки «не подтверждено» и подтверждение — только облако.
- **Жизненный цикл привязан к пользователю (D10):** экземпляр создаётся при
  включённой настройке `mesh.enabled` (по умолчанию ВЫКЛ — посадка полный
  no-op, ни линка, ни маяка, ни потоков; web — `null` без dart:io),
  `applyMeshSettings` стартует/останавливает; крючки: init() (автологин),
  `myId`-сеттер (логин → старт, выход → stop), `wakeRemoteStorages()` →
  `mesh.wake()` (discovery + hello = догон по LAN). Ключи и пиры — в per-user
  секретах (`mesh.identity`/`mesh.peers`), переживают выход.
- **Релея:** источник события — ПИР (`onRemoteRegistryChange(..., meshDeviceId:)`):
  хвост (`pullTail`) и модели (`pullModels`) читаются из пира; расхождение
  `prevHash` — игнор (остаётся облако). Объявления пирам — ТОЛЬКО головы,
  подтверждённые облаком в этой сессии (`noteConfirmedRegistries` в
  syncWithRemoteStorage и после входящих из облака; `helloHeads` — все
  локальные). `MeshTailData.meta` несёт parentId — протокол его не разбирает.
- **Пересылка (PR 4 — полный набор правил 2.5):** ветки `RemoteStorageUnavailable`
  и выход без хранилищ зовут `forwardPendingEdits` — последняя версия модели +
  база (head-пакет очереди). Пакеты собираются ПО ПИРНО и обрабатываются
  по одному (`_packageChain`: окно «решение → очередь» у параллельных пакетов).
  Приём: повтор — дедуп по `ref`; эхо (состояние равно присланному) — skip;
  нет ожидающей правки И состояние равно базе (или модель новая с известным
  родителем — и с базой создания тоже) — применить + очередь; своя правка
  у получателя — 3-way ребейзом облака (`rebaseModelForMesh`, local —
  получатель, remote — приславший, old — база отправителя), конфликт одного
  поля — остаётся своё + слушатели конфликта (правило 3); состояние != базе
  без своей правки — 3-way (local — приславший, remote — подтверждённое),
  конфликт — подтверждённое выигрывает (правило 4); новая модель без известного
  родителя — не применяется (правило 5; внутрипакетные цепочки
  домен→список→задачи видят родителя из того же пакета); удаление против
  правки — правка остаётся (правило 6); все решения терминальны — пакет
  ACK-ится, отказ пакета только структурный (не-Map JSON). База читается
  адресно: `LocalStorage.getHistoryHeadItem` (Isar + зеркало
  MemoryLocalStorage, == `getNextItemsFromHistoryQueue()[id]`).
- **Снятие эха (правило 8):** принятое от пира не переотправляется ЕМУ
  обратно — отметка «принято по mesh» (модель → источник → JSON) живёт,
  пока правка стоит в очереди (`_pruneReceivedStates`); слияние (merged)
  может уехать источнику как ускорение — отметка ставится на ПРИНЯТЫЙ
  конверт, не на merged. Без фильтра правка автора ходила бы по кругу
  (сходилось коллизией равных состояний — некритично, но chatter).
- **Счётчик и конфликты при приёме:** очередь меняется вне saveModel →
  `notifyPendingChangesFromMesh()` (метки «не подтверждено» сразу,
  находка ревью PR 3); конфликт правила 3 уведомляет слушателей через
  `informMergeConflictFromMesh` (окончательно решит облако).
- **Проверки вместо правил (D8):** получатель валидирует конверт — известные
  фабрики (`FirebaseStorage().models`), цепочка по `prevHash`/`tHash()`,
  пары `kAllowedParentTypes` для опознанных контейнеров, известный родитель
  для создаваемых моделей; отправитель фильтрует по ПИРУ (v1 — только свои
  устройства: `clustersAllowedFor` = `peer.userId == myId`; v2 сузит по
  `participantsIds`) — колбэки `MeshEnvelopeProvider` несут `deviceId`,
  сигнатуры менять не нужно. Валидация ЦЕЛОГО пакета до применения
  (полуприменённых конвертов не бывает).
- **Диплинк сопряжения (шаги 11/47):** `kinnee://meshPair[?d=<payload>]` →
  `mapMeshPairLinkToRouterUri` (deep_links.dart, общий маппер
  `mapDeepLinkToRouterUri`) → зарегистрированный маршрут `/meshPair`
  (`kMeshPairRouteName`, таблица routes app.dart; `MeshPage(repo, {d})`)
  — payload попадает в поле ручного ввода, подключения по ссылке нет
  (D6: подтверждает второй экран).
- **Ферма-грабли mesh (31.12.2026, PR 4):** (1) самоприём broadcast'а маяка
  на части сетей — sighting с собственного LAN-адреса И своего
  listener-порта режется в `_matchBeacon` (иначе dial-to-self: метка своя
  для пира = HMAC попарного ключа; peer на той же машине отличается
  портом — проходит, loopback-тесты живого маяка зелёные); (2) LAN-линк
  биндит ЭФЕМЕРНЫЙ порт — рестарт приложения делает все адреса пиров
  устаревшими, переучивание маяком ~15-45 с (не рестартовать между
  сопряжением и сценарием); (3) debug-JIT криптора рукопожатия на low-end
  (MT6771) ~5.5 с — бюджет handshakeTimeout 30 с, ферменные mesh-e2e
  гонять на debug терпеливо (сопряжение ~10-14 с) или на release; (4)
  `dart:developer.log` в logcat standalone-APK НЕ попадает — meshLog
  печатает print'ом; (5) «aviation+Wi-Fi» на стенде фермы НЕ изолирует
  от облака (роутер с uplink: RTDB достижим из Wi-Fi) — честный офлайн
  для доставки по mesh требует сети без uplink, иначе 'Sync deferred
  (offline)' не появится и пересылка не триггерится; (6) MeshPairingListener
  в builder'е MaterialApp.router живёт НАД Navigator'ом — диалог одобрения
  только через navigatorKey делегата (тест mesh_pairing_listener_test).
- **Сопряжение (D6):** QR `type: 'meshPair'` (оффер: ключи + адрес LAN) +
  подтверждение на экране первого устройства (глобальный диалог —
  `MeshPairingListener` в app.dart builder, поток `Repository.meshPairingRequests`
  — стабильный форвардер поверх ленивого mesh-инстанса). Ручной ввод payload —
  на странице mesh. Health маяка (`sendHealthy`/`lastSendError`) — в настройках
  mesh: сети, блокирующие broadcast (находка A15: EPERM при таргете broadcast,
  unicast работает), показываются честной подписью.
- **Не перевозится (D1):** приглашения, push-токены, интенты, правила
  уведомлений, секреты, настройки. Перевозится тот же канонический JSON, что
  едет в облако.
- Тесты: движок — `test/mesh_storage_test.dart` (+соседи `mesh_*`), посадка —
  `test/mesh_landing_test.dart`, интеграция — `test/mesh_repository_relay_test.dart`,
  UI — `test/mesh_page_test.dart`.

- Крючки — таблица 2.3 дизайна (`reports/51-mesh-storage-design.md`), реализованы в `mesh_sync.dart` + `repository.dart`; отдача — `MeshEnvelopeProvider` из локального хранилища. История: приём пакетов безопасными правилами v1 (состояние равно базе / эхо / дедуп по `ref`, спорные — отказ) — PR 3, полный набор правил 2.5 — PR 4.

## Холодная копия (RFC #211, этап 1 PRIVATE_OWN: только backup, без offload)

Переехало дословно из AGENTS.md §3 «Тесты» (ужатие 02.01.2027, карта переезда — `reports/agents-compression-map.md`).

Дизайн — `~/.opencode/plan/kinnee-roadmap/reports/211-cold-storage-design.md` (ред. 2, решения Q1–Q8 от 31.12.2026). Слои (D2): `lib/repository/cold/` (контур + формат + крипто) и семейство `ColdBlobProvider` — тонкие адаптеры над облаками (WebDavBlobProvider/S3BlobProvider/FileBlobProvider — PR-3/4/5). **Холодный контур — НЕ `RemoteStorage`** (не документный синк-транспорт) и не MeshStorage: общий код — в repository, транспорт — пути-байты, ни моделей, ни репозитория; ColdBlobProvider — блоб-провайдер ХОЛОДНОГО контура (шифрованный CAS-архив), не рабочее и не локальное блоб-хранилище (`CaptureAudioStore`). Все четыре транспорта тёплые; холодный контур от их выбора не зависит (снапшот несёт карту «домен → хранилище», `domainStorages`); Supabase/Appwrite как блоб-хранилище НЕ используем (был бы пятый `RemoteStorage` с сырыми методами).

- **Инварианты I1–I9 (D-разделы 5):** локальные данные контур не трогает никогда (I1); курсоры двигаются только после read-your-write публикации (I2); любой блок до расшифровки сверяется с хэшем имени (I3); ни один путь не пишет в облако plaintext, кроме имён манифестов и размеров (I9). Секреты (MK, креды облаков) — `SecretStore` per-user (secure storage — PR-3), в Isar только метаданные (`CloudAccountMeta`).
- **Формат блока `KCB1`** (`cold_format.dart`, D5): magic, версия `kColdFormatVersion = 1` (новее — fail-closed, как замок схемы), AAD = заголовок [0..56), zlib до шифрования (`package:archive`), имя = hex SHA-256 файла → `cas/ab/<hash>.blob`. Детерминированный nonce = HMAC-SHA256(nonceKey, kind‖plaintextHash)[0..12] (D6): неизменные корзины при компакции не перезаливаются; манифест — случайный nonce.
- **Ключи** (`cold_keys.dart`, D6/D11): MK — случайные 256 бит, один на пользователя; обёртки в манифесте — фраза (Argon2id m=64 МиБ t=3 p=1 / PBKDF2 web) и recovery key (Crockford 13×4) — ОБЕ отдельны от секрета входа (решение Q3, опции нет). Подключи — HKDF-SHA256, salt `kinnee.cold.v1`, info `data`/`nonce`.
- **Типы `CloudAccountMeta`/`ColdStorageEntry`** — op-items `OperationalBox` (`cold.account.*`/`cold.entry.*`), по чек-листу шага 22, но **синком не ездят** (D1: чтение `models/$mid` открыто любому аккаунту — метаданные копии в RTDB не едут; новое устройство узнаёт о копии из самого облака). В `kAllowedParentTypes` не входят, parents не несут.
- **Read-примитивы** `LocalStorage` (дизайн 4.2): `forEachCurrentModel` (строки historyIdx==0 как хранятся — байт-стабильность дедупа), `readRegistryTail(packedTo)` (головы + хвосты реестров), `historyWindowIds()` (pending-сигнал, Ф15). Зеркало обязано в `test/testing/memory_local_storage.dart`.
- **OperationalBox — upsert по name** (PR-2, ревью #240): `setOperational`/`storeOpItem` переиспользуют id существующей строки (раньше append-only — контур писал `cold.state` каждый цикл, box рос неограниченно, а `findFirst()` читал СТАРЕЙШУЮ строку). Читатели op-ключей всегда получают последнее значение.
- **Манифест v1** (`cold_manifest.dart`, D9): истина — неизменяемые `manifests/<seq>-<hash>.enc` (CAS), `manifest.enc` — кэш-указатель (D4). Слияние коммутативно: дедуп deltas по `key`, pending по `by`, snapshot max seq. `relay: []` — этап 2, не наполнять (R17).

## Слои и пакеты по ролям (конвенция, ред. 2 — 2.01.2027)

Роли композируются; **пакет = граница изменений**: то, что меняется вместе, живёт в одном пакете.

1. **models** — модели (User, Domain, Task, TimelineEvent, RawThought, Contact…). База: от неё зависят все.
2. **core (ядро)** — синк: реестры, 3-way ребейз, окно отправки; фасад Repository; **только порты, которые ядро само потребляет** (LocalStorage, транспорт синка). Ядро НЕ владеет контрактами подсистем и не знает подсистем.
3. **Пакеты-подсистемы** — каждая владеет СВОИМ контрактом, чистой логикой и интеграционным клеем (цепляется к крючкам ядра init/myId/wake), зависит от core+models:
   - `mesh`: протокол, конверты, крипто, линк/маяки, MeshSync;
   - `cold`: формат KCB1, крипто, манифест, контур бэкапа/restore;
   - `stt`: контракт движка, whisper-FFI, очередь (шаг 17);
   - перспектива: mesh-хранилище (публичные/семейные данные; физика = истина + архив, доставка = mesh), mesh-compute (#219).
4. **Адаптеры** — реализации контрактов, только они импортируют ядро: `local_storage` (Isar — **источник истины**, уникальная роль, не «адаптер» в бытовом смысле), `remote_storage` (RTDB/Appwrite/Supabase/Firestore — транспорты синка), `cold_providers` (WebDAV/S3/файл), нативные движки STT.
5. **Приложение** — composition root: собирает пакеты и адаптеры; над ним BLoC/state → UI.

**Инвариант (никаких спагетти):** реализации ролей не импортируют реализации других ролей — только контракты; ядро не импортирует подсистемы; подсистемы цепляются к ядру только через объявленные им крючки.

**Следствия:** изменение маяков mesh → релиз только `mesh`, ядро не затронуто; C++/Rust-переписывание — пофакетно (например, только `core`). Контракт принадлежит пакету, чьё поведение он определяет; ядро владеет только портами, которые само потребляет.

**Блобы:** локальные (CaptureAudioStore) и холодные (шифрованный CAS) — похожи по форме (контейнер блобов + адаптеры), различны по роли: не сливать. Общий контракт-паттерн выносить при третьем потребителе блобов; идентичность блоба — SHA-256 (CAS-имена холодного; `audioSha256` локальных — аддитивно, #211).

**Физическая миграция (шаг 60)** — инкрементальная, по границам изменений: контракты отделяются от реализаций по подсистемам, начиная с лёгких (stt, cold), ядро последним. До завершения миграции физическая раскладка `lib/repository/mesh`, `lib/repository/cold` остаётся рабочей, владение уже трактуется по этой конвенции.
