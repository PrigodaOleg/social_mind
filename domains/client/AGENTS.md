# AGENTS.md

## 1. Проект

Клиентское Flutter-приложение "Kinnee" — на русском «Близкие» (пакет `kinnee`) — таск-менеджер с доменами,
пользователями и задачами. Хранит данные локально (Isar) и синхронизирует их с удалённым
хранилищем (Firebase Realtime Database) через собственный слой `Repository`.

## 2. Команды

- Версия Flutter: **stable 3.50.2** (Dart 3.13). Пинится в CI (`flutter-version:
  3.50.2` во всех воркфлоу с subosito/flutter-action) и floor'ом `sdk` в
  `pubspec.yaml` (>=3.13.0). Подъём версии — осознанный шаг: обновить
  `flutter-version` во всех воркфлоу, floor в pubspec, прогнать `flutter pub
  upgrade`, закоммитить новый `pubspec.lock` и прогнать тесты локально.
- Установка зависимостей: `flutter pub get` — `.github/workflows/dart.yml:40`
- Тесты: `flutter test` — `.github/workflows/dart.yml:56`
- Сборка APK: `flutter build apk --split-per-abi --dart-define ...` — `.github/workflows/dart.yml:66-72`
- Сборка web: `flutter build web --release --base-href /social_mind/ --dart-define ...` — `.github/workflows/dart.yml:77-82`
- Настройка Firebase/FlutterFire (разово, локально): `firebase_setup.ps1`

## CI/мерж (кратко)

- Ветка для PR — от свежего `origin/main` (git fetch + merge-base): иначе в PR уедут чужие коммиты.
- CI зелёный ≠ «мержится»: branch protection может требовать approving review. Мерж с `--admin` или ожидание ревью — согласуется с пользователем.
- Тяжёлые Gradle-джобы в CI — прогрев кеша Gradle + кеширование `~/.gradle` (Maven-троттлинг раннеров). Параллельные Gradle-сборки локально запрещены.
- HTTP/3 (QUIC) зоны kinnee.app выключен специально (сети РФ блокируют UDP 443) — не включать без проверки из РФ-сетей.
- TestFlight публикуется осознанно: push в `release/testflight` или dispatch. Cloudflare Pages: проект создаётся шагом `pages project create` (см. deploy-landing.yml).
- Детали (пуши, iOS-подпись, деплои, офлайн-логин): `docs/ai/05-build.md`, раздел «CI/мерж и пуш-инфраструктура».

Кодогенерация: команда запуска `build_runner` в репозитории не найдена (пакет есть в
`pubspec.yaml:89`, но скрипта вызова нет). Существующий `lib/local_storage/isar/isar_storage.g.dart`
сгенерирован ранее, `build.yaml` отсутствует.

## 3. Тесты

- Расположение: `test/` — `repository_test.dart`, `models_test.dart`, `local_database_test.dart`.
- Логику с зависимостями (`Repository`) тестировать через моки: `class MockX extends LocalStorage`
  / `extends RemoteStorage` с `@override` нужных методов — `test/repository_test.dart:6-60`.
- Чистые функции (например `JsonHelper` в `models.dart`) — простые `test()` без моков,
  см. `test/models_test.dart`.
- Тесты, требующие реальную Isar-БД, инициализируют нативный бинарник в `setUpAll`
  (`test/isar_windows_x64.dll` / `test/libisar_linux_x64.so`) и закрывают БД в `tearDownAll` —
  `test/local_database_test.dart:16-38`.
- Тесты истории очереди (`Check history of ...` в `local_database_test.dart`) сбрасывают
  хранилище целиком (`resetStorage`) — `clearHistoryQueueHead` чистит только head-пакет,
  строки прошлых тестов на других индексах искажают семантику очереди.
- Device-e2e знакомства (`tool/run_acquaintance_e2e.sh` → `integration_test/acquaintance_e2e_body.dart`)
  работает НЕ на IsarStorage, а на in-memory заглушке `MemoryLocalStorage` из
  `acquaintance_e2e_body.dart`. Фиксы семантики очереди истории (база для 3-way ребейза:
  снимок состояния ДО изменения, неразрушающее чтение до `clearHistoryQueueHead`)
  нужно зеркалить и туда, и в `isar_storage.dart` — рассинхрон маскирует баги
  (rename домена не доезжал до второй стороны, хотя Isar-версия уже была исправлена).
- Стиль: `flutter_test`, `group('...', () { test('...', () async {...}); });`.
- Новый тест — файл `test/<name>_test.dart`, импорт кода через `package:kinnee/...`.
- Widget-тесты с кириллическими подписями: в `flutter test` текст набран квадратным тестовым шрифтом (глиф = 1em), поэтому на ширине телефона подписи переполняют `Row`/`DropdownButton` (`RenderFlex overflowed` — тест падает ещё до expect-ов), хотя на устройстве помещаются. Рабочая пара: ширина экрана 800 + `tester.platformDispatcher.textScaleFactorTestValue = 0.75` (пример — `test/login_sheet_keyboard_test.dart`).

### Знакомства и контакты (грабли прод-RTDB)

- `ContactList.contactList` хранит ID **Contact-моделей** (Contact = {userId, name};
  backlink — в `ContactList.link`), а не сырые User ID: UI контактов читает
  `getModels<Contact>`. `_addContact` (invitations.dart) создает Contact через
  `linkTo` и линкует новый список к пользователю — иначе ContactListBloc его не находит.
- RTDB-правила (`database/database.rules.json`) в таблице пар (тип родителя -> тип
  ребенка) ДОЛЖНЫ содержать пару `ContactList -> Contact`: без нее весь батч синка
  падает permission-denied (деплой пары 14.12.2026, коммит 0ad9a17).
- **Новый тип модели в иерархии = пара в таблице правил + сценарий в
  `tool/check_rules_backward_compatibility.py`.** Типа нет в таблице - запись
  отвергается и роняет весь батч синка (`permission-denied`), на устройстве это
  выглядит как «не сохраняется». Так с самого начала терялись события таймлайна
  и статусы: пар не было, в проде не было ни одной такой модели (фикс 15.12.2026).
  Проверка перед деплоем: `python3 tool/check_rules_backward_compatibility.py
  --base origin/main` (нужны firebase-tools и `JAVA_HOME` на homebrew-openjdk).
- Отказ записи у УХ = откат ЛОКАЛЬНЫХ правок: sync делает
  `_rollbackLastTransaction` + `clearHistoryQueueHead`, а `getItems` читает только
  `historyIdx == 0` (подтвержденное синком состояние) — несинхронизированная модель
  невидима даже локально. Симптом «сохранилось, но не видно» — первым делом
  `logcat | grep -i flutter` на permission-denied.
- QR-payload знакомства: `https://prigodaoleg.github.io/social_mind/join.html?d=<base64url(json)>`
  без padding; json `{type:'acquaintance', userId, name, storageKey, storageInstance}`
  (instance для прода closers-cd24f). Payload можно вводить руками в TextField
  «Данные QR-кода» — парсер принимает и https-URL, и `kinnee://join?d=`.
- domainJoin-приглашение живёт в ДВУХ копиях: каноническая `invitations/<id>` (туда пишут
  статус/голоса `acceptDomainInvitation` и `voteForInvitation`) и копия в инбоксе
  `invitations/by-user/<uid>/<id>` (её читает «Принять входящие знакомства»). Статус
  обязан дублироваться в инбокс (`_syncInboxStatus`), иначе копия остаётся pending и
  каждый тап обрабатывает приглашение заново (prod: POCO, 6 domainJoin). Guard
  идемпотентности — ЛЮБОЙ не-pending статус: после кворума статус `approved`, не `accepted`.
- Легаси-приглашения старого клиента лежат без поля `id`: `readRawPrefix` подставляет
  id из ключа узла (`withRemoteChildId`), иначе accept писал статус в пустой путь
  (`Rejected unsafe invitation path`) и слал дубли domainJoin.
- Дедуп в `createMutualDomain` должен проходить через `_addContact`: ранний `return
  existing` ДО контакта оставлял экран «Контакты» пустым при повторном принятии.
- Списки RTDB с «дырками» приходят словарём `{id: ''}`: `fromJson` каждого list-поля
  обязан принимать и Map (в firebase-хранилище `_normalizeRemoteLists` покрывает не
  всё — например `participantIds` у `Schedulable`). Симптом — `type '_Map<Object?,
  Object?>' is not a subtype of type 'Iterable<dynamic>'` из `getItem`, модель молча
  не читается.
- `No domain found for Invitation <id>` в логах — нормальный шум: модель Invitation
  без родителя-домена не маршрутизируется в remote как модель (статусы идут через
  `invitations/*`). Проверять инбокс — по `by-user/<uid>/<id>/status` в RTDB.
- Пуш-интенты публикует `PushIntentPublisher`, и только для задач
  (`task_assigned`/`task_completed`): приглашения, контакты и домены пуши не
  порождают — пустой `push_intents` в сценарии знакомства это норма.

### Синк и профиль (грабли прод-аудита 15.12)

- `Repository.me` кеширует экземпляр (`_cachedMe`). Любая сохраненная модель
  текущего пользователя — копия из профиля (`copyWithList`), входящая с remote,
  перебазированная синком — становится кешем через `_adoptMeIfMine`; настройки,
  `secrets` и `User.secret` (не сериализуются) переносятся из прежнего кеша.
  До фикса следующая запись `me` (например, `me.linkTo`) перезаписывала модель
  старым экземпляром — правка имени откатывалась. Ссылку на `me` не держать
  долго: брать `_repo.me` в момент использования.
- Офлайн-первый логин: регистрация в Firebase Auth проходит поздно
  (`authRemoteStorages`: при защите от перечисления email несуществующий
  аккаунт — это `invalid-credential`, а не `user-not-found`), после поздней
  регистрации модель пользователя пересохраняется.
- **Контракт транспорта: запись подтверждена сервером или брошено исключение.**
  `RemoteStorage.saveItems`/`deleteItems` возвращают число только после
  ответа сервера; нет сети / аккаунта / инициализации, сетевая или неизвестная
  ошибка → `RemoteStorageUnavailable` (репозиторий оставляет пачку и голову
  истории в очереди, `Sync deferred (<code>)` в логе); `permission-denied` у
  авторизованного → `RemoteStorageWriteCollision` (откат правок, как раньше).
  `saveRaw`/`saveRawChild` (push_tokens, приглашения) без авторизованного
  пользователя не пишут и возвращают `false` (у raw-записей нет очереди с
  повтором); офлайн с аккаунтом — как раньше, очередь SDK. Контракт
  реализован в `FirebaseStorage`; `CloudFirestoreStorage`/`SupabaseStorage` —
  todo.
  Completion SDK — не подтверждение: без сети `database.update()` висит, а
  после включения сети SDK выталкивает отложенную запись без авторизации —
  правила отвечают permission-denied (диагностика 15.12, POCO и A15: шторм
  `saveItems error (permission-denied)`); для путей без слушателя колбэк
  вызывается локально. Поэтому `FirebaseStorage` пишет только при
  `.info/connected` и `currentUser != null` (`isReady`). Слушателей на
  `models/` транспорт не держит: `getItems` читает только `get()` —
  отладочная `onChildChanged`-подписка текла (не отменялась, на каждый вызов)
  и ломала посылку «путь без слушателя».
- Очередь сама себя не отправляется: таймер синка одноразовый. Возврат сети —
  событие `RemoteStorage.connection` → репозиторий повторяет авторизацию
  (`_authenticatePendingStorages`: учетка офлайн-логина создается тем же
  паролем), обновляет подписки реестров, запрашивает сверку и будит синк.
  `_authenticateStorage` понимает и типизированные исключения транспорта
  (`InvalidCredentialException` → поздняя регистрация, `UserAlreadyExistException`
  → отказ), и строковые коды для транспортов без типов: после типизации auth
  в #92 одной строковой проверки стало недостаточно.
  После `stale-local-registry` — один доп. цикл через 5 с; серверные коды
  (`unavailable` и пр. при живом соединении) — ретрай через 30 с (для записей
  и удалений). `deleteModel` убирает правку той же модели из очереди — иначе
  синк удалил бы модель и тут же перезаписал.
- Сверка реестров (`requestRegistryReconcile` → `_reconcileRegistries` в
  начале цикла, под мьютексом, только при `isReady`): для `me` и его доменов
  реестра нет на сервере / локальная голова впереди → локальная копия
  сбрасывается на голову сервера (`LocalStorage.replaceRegistry`) и кластер
  ставится в очередь (`_requeueCluster` — обход по связям `children` от
  контейнера, без полного обхода хранилища; модели из `outgoingDeletes` не
  воскрешаются); контейнер вообще не синкался (пустой `registryId`) → кластер
  в очередь; реестр известен только на сервере → принимается (иначе первая
  запись создала бы второй реестр контейнера). Зачем: домен, созданный
  офлайн, живёт только в Isar — не в очереди и без реестра; любая запись `me`
  отвергается правилом `domainsIds/$did` (домен обязан быть в той же пачке).
  Реагировать можно только на определённый ответ сервера: ошибка чтения
  реестра = отмена сверки, а не «реестра нет» (`canReadRegistries`);
  непустой неподключённый `storageKey` контейнера — пропуск.
- Отказ первой записи нового контейнера не опознается сравнением голов по
  длине (удалённого реестра ещё нет) — раньше каждая итерация строила новый
  `registryId` и снова получала permission-denied. Теперь коллизия
  классифицируется (`_classifyCollision`): удалённый впереди → ребейз, головы
  равны → отказ с откатом, удалённый позади/отсутствует → сверка без отката
  (`RemoteStorageUnavailable('stale-local-registry')`). Откатанная пачка не
  порождает push-интерты и sync-события. Удаление, отвергнутое правилами:
  локально модель не трогаем, удаление из очереди убираем (иначе оно
  блокировало бы все записи), `_accessDeniedCallback`.
- Сигнал о блокировке синка (`addSyncBlockedListener` /
  `removeSyncBlockedListener`, текущий код — `syncBlockedCode`): цикл
  отложен с `not-authenticated` И все подключённые хранилища соединены
  (`isConnected`) → слушатели получают код **один раз** при переходе
  (`_setSyncBlocked` уведомляет только об изменении: каждый отложенный цикл
  не спамит); `null` — после цикла, подтверждённого сервером
  (`Sync completed` либо подтверждённые удаления). При офлайне код
  блокировкой аккаунта не считается; `offline` и серверные коды не
  сообщаются. UI — `HomePage` (StatefulWidget-обёртка над `HomeView`):
  MaterialBanner через `ScaffoldMessenger`, закрытие действует до следующей
  блокировки. В стеке могут жить несколько `HomePage` (выход → вход
  подменяют только логин), слушатель у них общий — перед показом
  `clearMaterialBanners()`, иначе баннеры встают в очередь. Ошибка
  слушателя глотается (`Sync blocked listener failed`): UI не роняет цикл.
- `createUserRemoteStorages` всегда ставит модель пользователя в очередь
  (`saveModel(me)`) и не рвётся на сетевой ошибке регистрации;
  `PushNotificationService.initOnLogin` вызывается из `_finishLoginSetup`
  экрана логина во всех трёх ветках (модель и `push_tokens/<uid>` появляются
  в remote без перезапуска).
- Имя контакта и заголовок приглашения берутся из `me.name` отправителя:
  пустое имя → «Знакомство с » и контакт с пустым именем.

### Web-e2e флоу руками (playwright-core)

Сборка: `flutter build web --release --base-href /social_mind/ --dart-define ...` (флаги —
в memory «Прод-Firebase e2e рецепт»). Локальная раздача с base href: каталог
`build/webroot/social_mind` — симлинк на `build/web`, сервер из `build/webroot`.
Драйвер: playwright-core (`npm i playwright-core --no-save` в `/tmp/web-e2e`),
`chromium.launch({channel: 'chrome'})`, клики по координатам bounding box
семантических узлов (`flt-semantics`, включаются кликом по `flt-semantics-placeholder`;
CanvasKit-текст в DOM не попадает). IconButton в семантике без подписи — искать по
позиции/размеру. Крашдерево: `[pageerror] DartError: ...` в консоли playwright.
Так же работает и против прод-Pages (URL `https://prigodaoleg.github.io/social_mind/`).

### Миграция Isar-схемы на web

Isar НЕ мигрирует старые БД: `Isar.open` падает (`no such index: ...`), если схема
изменилась (напр., добавился индекс `ModelBox_historyIdx`). Ловить исключение
снаружи недостаточно: коннект упавшего open остаётся жить, и `deleteDatabase`
из той же сессии блокируется (onblocked) — пересоздать БД в том же запуске нельзя.
Рабочий путь (isar_storage.dart init): флаг в sessionStorage → `deleteDatabase` →
`window.location.reload()`; на свежей загрузке open проходит. Вне web — guard'ы
`_ready` (деградация в офлайн). Утилиты — `web_idb_web.dart`/`web_idb_stub.dart`
(условный импорт: `package:web` ломает VM-тесты через dart:js_interop).

## 4. Правила правки кода

- Модели данных → `lib/repository/models/` (новый файл — `part of 'models.dart'`, см. `user.dart`, `task.dart`).
- Работа с хранилищами/синхронизация → `lib/repository/repository/repository.dart`.
- Локальное хранилище → `lib/local_storage/` (интерфейс `local_storage.dart`, реализация `isar/`).
- Удалённое хранилище → `lib/remote_storage/` (интерфейс `remote_storage.dart`, реализация `firebase_realtime_database.dart`).
- Бизнес-логика (BLoC) → `lib/state/<feature>/<feature>.dart`, регистрируется в `lib/state/state.dart`.
- Экраны → `lib/ui/pages/`, общие виджеты → `lib/ui/widgets/`, экспорт — в `lib/ui/ui.dart`.
- Роутинг/маршруты → добавлять страницу в таблицу `routes` в `lib/app.dart`.
- Локализация → строки в `lib/ui/l10n/app_en.arb` и `app_ru.arb`.
- **Никаких хардкодов видимых пользователю строк поверх локали** (fallback-заголовки
  уведомлений, имена Android-каналов, действия): только ARB + `flutter gen-l10n`.
  Вне виджетов (сервисы, фоновая изоляция) локаль выбирается по
  `PlatformDispatcher.instance.locale` с тем же фолбэком на en, что в
  `MaterialApp.localeResolutionCallback` (см. `PushNotificationService.stringsFor`).
- **Легаси-названия не упоминать даже в комментариях** (старое имя приложения,
  старые id каналов/пакетов/deeplink). В коде старый идентификатор допустим только
  там, где без него не работает очистка legacy (например, удаление старого канала
  уведомлений), без пояснений со старым именем.
- **Специфика хранилища не просачивается в модели**: `fromJson` моделей agnostic
  к транспорту. Всё, что специфично для RTDB (списки-словари `{id: ''}`, подстановка
  `id` из ключа узла), живет в `lib/remote_storage/firebase_realtime_database.dart`
  (`normalizeRemoteLists`, `withRemoteChildId`). Новое list-поле модели добавить
  и в `rtdbListFields` (вложенные — в `rtdbNestedListFields`).
- **Общая логика не зашивает типы моделей и цепочки родителей**: поиск предка -
  `Repository.ancestorIdOf<T>` / `findAncestor<T>` (любая глубина вложенности);
  семантика событий по типу модели - через реестр интерпретаторов
  (`PushIntentPublisher.registerInterpreter`), а не `is`-проверки в общем цикле.
- В проекте применяется принцип local-first: локальное хранилище — источник истины, все записи моделей сначала локально, обмен с удалёнными хранилищами — только в фоне (таймер + подписки на реестры); UI и bloc'и не должны ожидать сетевых операций. Подробно — `docs/ai/01-architecture.md` (раздел «Принцип local-first»).

## 5. Запреты (не редактировать)

- `lib/**/*.g.dart` (генерируется, напр. `isar_storage.g.dart`)
- `lib/ui/l10n/app_localizations*.dart` (генерируются из `.arb`)
- `lib/firebase_options.dart` (генерируется FlutterFire CLI)
- `pubspec.lock`, `.dart_tool/`, `build/`
- `android/`, `ios/`, `macos/`, `windows/`, `linux/`, `web/` (нативные проекты Flutter)
- `.env`, `android/app/google-services.json` (секреты/креды)

## 6. docs/ai/

- `docs/ai/00-overview.md` — факты о структуре, слоях, роутинге, зависимостях, тестах и CI проекта.
- `docs/ai/01-architecture.md` — слои, зависимости между ними, границы ответственности, поток данных от UI до хранения.
- `docs/ai/02-conventions.md` — соглашения Dart/Flutter в проекте: именование файлов и классов, структура виджетов, обработка ошибок, логирование, работа с асинхронностью.
- `docs/ai/03-state.md` — выбранный подход к состоянию, где живёт бизнес-логика, как состояние передаётся между экранами, как тестируется.
- `docs/ai/04-navigation.md` — роутинг, список экранов, вложенность, передача параметров, deeplinks, созранение истории навигации между запусками.
- `docs/ai/05-build.md` — сборка, flavors, переменные окружения, кодогенерация, тесты, CI — с точными командами; там же раздел «CI/мерж и пуш-инфраструктура».
- `docs/ai/07-glossary.md` — доменные термины проекта и их соответствие классам в коде.
- `docs/ai/08-supabase-setup.md` — настройка облачного проекта Supabase: создание проекта, миграции, ключи, realtime, RLS и стоимость.
- `docs/ai/09-fcm-setup.md` — настройка Firebase Cloud Messaging: кабинеты Firebase/Apple, APNs, платформенная поддержка, отправка и тест пушей.
- `docs/ai/10-timeline.md` — инварианты и гочи таймлайна Life & Energy: раскладка, правила пилюль, жесты, групповой вид, тесты, device-дебаг.

## 7. Доменные термины

- `Model` — базовый класс всех сущностей (`id`, `children`/`parents`-связи, `sync`).
- `Domain`, `User`, `Task`, `TimelineEvent` — конкретные модели, наследники `Model`.
- `ContextStateNode` (и `FatigueState` и т.п.) — статус пользователя, первая заготовка механизма экспонирования (см. `docs/ai/01-architecture.md`, «Экспонирование»).
- `Registry`/`Transaction` — журнал изменений модели для разрешения конфликтов синхронизации.
- `Repository` — фасад, объединяющий локальное и удалённое хранилище, точка входа для UI/BLoC.
- `LocalStorage`/`RemoteStorage` — абстракции хранения (Isar / Firebase Realtime Database).
- `SyncStatus` — состояние синхронизации модели (`synced`/`syncing`/`no`).
- `NavStackEntry` — элемент сохранённого стека навигации (декларативный роутер).
- rebase/merge conflict — процедура слияния локальных и удалённых изменений модели.

## 8. Таймлайн Life & Energy

- Слои: чистая раскладка `lib/timeline/` → экран `lib/ui/timeline/life_timeline_screen.dart` (+ `timeline_painters.dart`) → `TimelineBloc` `lib/state/timeline/timeline.dart` (граф из Repository; экран наполняет `_mockStore` из BlocListener).
- Источник данных — только `TimelineBloc`: мутации канвы — команды bloc (`TimelineRescheduled`, `TimelineSharedTaskCreated`), статусные правки — `saveModels` + `TimelineInit`. Резоллер читает UI-созданные связи (задачи из `TaskList.tasks`, домены из `me.children`).
- `TimelineState.revision` (счётчик эмиссий) обязателен — Equatable глушит emit на deep-equal графах из кэшированных инстансов.
- Два режима канвы (Сжатый/Шкала), правила пилюль П1–П19, зоны коллизий по честным пересечениям капсул, слайд дня «бесшовный лист», недельный скраббер. Геометрия группового вида не зависит от выделенной нити.
- Все гочи (инварианты раскладки, жесты, метки, групповой вид, тесты, device-дебаг): **`docs/ai/10-timeline.md`** — при работе с таймлайном читать его.
