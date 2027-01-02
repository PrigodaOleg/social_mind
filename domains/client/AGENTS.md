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
- Flutter 3.50 формально депрекировал in-SDK `package:flutter/material.dart`
  (замена — standalone `package:material_ui`; info `deprecated_member_use`,
  522+ таких info в нетронутых файлах репо). Миграция — единый общерепозиторный
  PR с `dart fix` (новая зависимость в pubspec), по одному файлу не чинить и
  не считать такие info регрессией своего PR.
- Установка зависимостей: `flutter pub get` — `.github/workflows/dart.yml:40`
- Тесты: `flutter test` — `.github/workflows/dart.yml:56`
- Сборка APK: `flutter build apk --split-per-abi --dart-define ...` — `.github/workflows/dart.yml:66-72`
- Сборка web: `flutter build web --release --base-href /social_mind/ --dart-define ...` — `.github/workflows/dart.yml:77-82`
- Настройка Firebase/FlutterFire (разово, локально): `firebase_setup.ps1`

## CI/мерж (кратко)

- Ветка для PR — от свежего `origin/main` (git fetch + merge-base): иначе в PR уедут чужие коммиты.
- CI зелёный ≠ «мержится»: branch protection может требовать approving review. Мерж с `--admin` или ожидание ревью — согласуется с пользователем.
- Тяжёлые Gradle-джобы в CI — прогрев кеша Gradle + кеширование `~/.gradle` (Maven-троттлинг раннеров). Параллельные Gradle-сборки локально запрещены. Кеш скоупится по ветке: на push в main тяжёлые джобы не идут, поэтому свежий main-скоупед кеш держит ежедневный `cache-keeper.yml` (cron + workflow_dispatch, ключ побайтово как в dart.yml) — PR-ветки стартуют тёплыми, холодный старт с волной 429 больше не роняет первые джобы веток (падение e2e-android в PR #123 19.12).
- HTTP/3 (QUIC) зоны kinnee.app выключен специально (сети РФ блокируют UDP 443) — не включать без проверки из РФ-сетей.
- TestFlight публикуется осознанно: push в `release/testflight` или dispatch. Cloudflare Pages: проект создаётся шагом `pages project create` (см. deploy-landing.yml).
- Релизные версии (шаг 50): единый источник — `tool/release_version.sh` (versionName из тэга `vX.Y.Z`, монотонный versionCode — минуты эпохи; тэг = точка выката), все сборки передают `--build-name/--build-number` явно; AAB — `flutter build appbundle` в джобе build; черновик RuStore — `tool/rustore_draft_upload.py` (секреты только из env). Детали и ограничения API — `docs/ai/05-build.md`, «Релизные версии и витрины».
- iOS-джобы CI (`build-ios`, `e2e-ios-simulator`) отключены (`if: ${{ false }}`) — GitHub не выдаёт macOS-раннеры. Локально: `flutter test` (+ `test/libisar_macos.dylib`), `tool/run_firebase_emulator_tests.sh`, `make test-auth-e2e-ios`; iOS-сборка — `make ios`. Позже — свой self-hosted раннер (детали — `docs/ai/05-build.md`, «iOS-джобы CI отключены»).
- Детали (пуши, iOS-подпись, деплои, офлайн-логин): `docs/ai/05-build.md`, раздел «CI/мерж и пуш-инфраструктура».

Кодогенерация: команда запуска `build_runner` в репозитории не найдена (пакет есть в
`pubspec.yaml:89`, но скрипта вызова нет). Существующий `lib/local_storage/isar/isar_storage.g.dart`
сгенерирован ранее, `build.yaml` отсутствует.

## 3. Грабли — навигатор

Детали живут в `docs/ai/`: тематические блоки бывшего §3 «Тесты» (≈1100 строк) переехали туда
дословно — карта переезда «факт → файл» в `reports/agents-compression-map.md`. Правило:
работаешь с темой из таблицы Б — прочитай указанный файл (целиком раздел), даже если тема
кажется знакомой: таблица сообщает, что тема СУЩЕСТВУЕТ, а не заменяет её. Здесь — только
то, что нужно каждой сессии всегда (А), и сама таблица (Б).

### А. Правила уровня «всегда»

- **Local-first.** Локальное хранилище (Isar) — источник истины; все записи моделей сначала
  локально, обмен с удалёнными хранилищами — только в фоне (таймер + подписки на реестры);
  UI и bloc'и не ждут сетевых операций. Полная формулировка — §4 (последний пункт), механика —
  `docs/ai/01-architecture.md`, «Принцип local-first», грабли — `docs/ai/15-sync-gotchas.md`.
- **RG1: мысли приватны, содержание не в логах.** Содержание мысли (текст, расшифровка,
  аудио) в логах ЗАПРЕЩЕНО — только id/длительность/причина. Читаемость `RawThought` по id
  любым аккаунтом — известное ограничение, release-gate RG1 перед 1.0.0 (критерий: мысли не
  читаемы по id никем, кроме владельца) — пункт (8) чек-листа нового типа ниже,
  `docs/ai/16-capture.md` («Приватность/логи»).
- **Замороженная схема Isar — оперативные данные только через `OperationalBox`.** Схему
  коробок Isar не менять без нужды: у Isar нет миграций, старая база не открывается новой
  схемой; данные моделей — JSON-документы в универсальных коробках, их эволюция схему не
  трогает. Журнал миграций `schema.data_migrations`, `schema.refetch_last_app_version`,
  op-items `cold.account.*`/`cold.entry.*` — строки `OperationalBox` через штатные
  `getOperational`/`setOperational`, без изменения схемы Isar и интерфейса `LocalStorage`
  (`setOperational`/`storeOpItem` — upsert по name, не append-only: PR-2 #240, иначе box
  растёт неограниченно, а `findFirst()` читает старейшую строку). Если схема коробок всё же
  меняется — только аддитивно, с проверкой открытия базы
  предыдущей версии. Принцип — `docs/ai/01-architecture.md`, «Эволюция схемы данных»;
  детали — `docs/ai/15-sync-gotchas.md`, «Схема данных».
- **`repository.dart` — CRLF.** `lib/repository/repository/repository.dart` целиком в CRLF
  (ещё `lib/ui/pages/task_list.dart`; остальные правленные файлы — LF). Правка скриптом на
  python в текстовом режиме (`open(p).read()`/`write`) молча перекодирует весь файл в LF —
  diff раздувается до ~7800 строк. Для скриптовых правок открывать в бинарном режиме
  (`open(p,'rb')` / `b.replace(b'\n', b'\r\n')`) и сверять `git show --stat` после коммита
  (число строк diff ≈ число реально правленных строк). Инструмент edit с CRLF-файлами иногда
  не находит oldString — тогда python в бинарном режиме (кейс PR #195, 28.12.2026).
- **Dart 3 switch: непустой case завершает switch.** Fall-through есть только у ПУСТЫХ
  case. Добавляешь «только print»-case к группе отправляющих исходов — отправка не
  выполнится. Фикс: группировка меток (`case A: case B: case C: <тело>`) и комментарий у
  группы (найдено тестом в PR #233, partialHome).
- **Guard зомби-репо — `_loggedOut`.** После выхода `myId` падает в персистентный
  `getUserId()`, проверка `myId == null` не работает. `set myId(null)` ставит флаг
  `_loggedOut`, вход снимает; guard стоит в `_delayedSync` и `_onRemoteConnected` (PR #232:
  флак auth-e2e негативов «на main» закрыт). Харнесс негативов — `attemptLogin` +
  `LoginOutcome.invalidCredentials` (защита от перечисления). Тесты с `myId` — `docs/ai/18-test-gotchas.md`.
- **Мерж — только при полностью зелёном CI** на актуальной голове ветки, включая ревью
  пользователя. Одобрение кода без зелёного CI = ждать; pending/fail джобы — не мержить,
  `--admin` для обхода не использовать (случай #156, 23.12.2026). Порядок: сессия доложила →
  пользователь проверил checks → «зелёный, готов» → мерж по слову. Согласование `--admin`/
  ревью — «CI/мерж» в §2.
- **Таймаут задачи старта не разлогинивает** — правило и условия в §4
  (`SplashScreen.stackAfterStart`): локальный пользователь входит по сохранённому стеку или
  на «Сводку», логин — только без локального пользователя.
- **Рекордеру — АБСОЛЮТНЫЙ путь** от хранилища (`CaptureAudioStore.recordingPath`): плагин
  `record` открывает путь как есть — без резолва и без создания каталогов; логический
  `thoughts/<id>.wav` живёт только в модели. Отказ старта ≠ отказ в праве (`VoiceOutcome`).
  Остальное о захвате — `docs/ai/16-capture.md`.
- Ниже — **чек-лист нового типа** (шаг 22; все 10 пунктов, на него ссылаются
  `docs/ai/15`, `16`, `17`):

- **Новый тип модели в иерархии = только клиент, БЕЗ передеплоя правил
  (шаг 22, решение 21.12.2026).** Чек-лист: (1) класс `part of 'models.dart'` +
  фабрика в обеих таблицах (`LocalStorage.models` и `RemoteStorage.models`);
  (2) `static const jsonListPaths` + фикстура в `test/model_json_shape_test.dart`
  (фикстуры живут в `test/testing/model_samples.dart` и несут parents);
  (3) строка в манифесте `kAllowedParentTypes`
  (`lib/repository/models/hierarchy.dart`) - правила и матрицу НЕ трогать,
  kStorageProtocolVersion новый тип не поднимает никогда; (4) ребёнок
  связывается через `children` (домен пользователя - `domainsIds`), новая
  link-карта запрещена без отдельного решения (изменение контракта
  хранилища); (5) тип существующей модели неизменяем - смена природы
  сущности = новая модель с новым id, не ретайп; (6) при необходимости -
  интерпретаторы пушей/уведомлений, экспонирование (копия - отдельный тип со
  своей записью в манифесте); (7) старый клиент тип пропускает (фабрика
  возвращает null) - новое поведение UI не должно предполагать, что партнёр
  увидел модель. Debug-пара вне манифеста ловится assert'ом `Model.link`,
  полнота манифеста - `test/hierarchy_manifest_test.dart`. Особые случаи:
  (8) ПРИВАТНЫЙ ПО СМЫСЛУ тип (виден только владельцу, как мысли
  RawThought шага 16) = НЕ БЛОКИРУЕТ новый тип: конверт даёт форму, не
  доступ (не-User модель читает/пишет любой авторизованный - T3), поэтому
  приватный по смыслу тип реализуется с известным ограничением
  «читаемость по id любым аккаунтом» и ВЕШЕТСЯ В RELEASE-GATE перед
  публичным релизом: отдельное решение (а) класс доступа «только владелец»
  (правила + матрица + деплой; в правилах появится второе имя типа -
  осознанное исключение из «ровно один тип 'User'», сторож
  `firebase_rules_test` обновить) или (б) шифрованный/локальный домен
  (шаг 23: мысли не покидают устройства в открытом виде). Живой пример -
  RG1 шага 16 (design `16-capture-layer-design.md` §8.6): мысли
  RawThought читаемы по id, компенсации - uuid v4 без перечисления,
  приватность местом хранения (личный домен, копий и пуш-интов нет),
  запрет логирования содержания; сторож-тест - `capture_privacy_test`.
  КРИТЕРИЙ ГЕЙТА: мысли не читаемы по id никем, кроме владельца.
  (9) тип-КОНТЕЙНЕР кластера (как
  Domain/TaskList) = `isUserCluster` + `clusterCopy` + `rebindUserRefs`
  (слияние учёток, шаг 52); (10) имя 'User' ЗАРЕЗЕРВИРОВАНО - ключа в
  манифесте нет и быть не может (корень иерархии), тип 'User' в правилах -
  граница владения.

### Б. Маршрутизатор: тема → где читать

Легенда: `15` = `docs/ai/15-sync-gotchas.md`, `16` = `docs/ai/16-capture.md`,
`17` = `docs/ai/17-rtdb-rules.md`, `18` = `docs/ai/18-test-gotchas.md`, `01`/`04`/`05`/
`10`/`11` = соответствующие `docs/ai/NN-*.md`.

**Тесты** (команды и CI — `05` «Тесты», «CI: полный пайплайн»)

| Тема / грабли | Суть (одной строкой) | Читать |
|---|---|---|
| Моки и стиль тестов | `class MockX extends LocalStorage`/`RemoteStorage` с `@override`; чистые функции — `test()` без моков; `flutter_test` `group`/`test`; новый файл `test/<name>_test.dart`, импорт `package:kinnee/...` | 18 «Устройство тестов» |
| История очереди в тестах | `Check history of ...` сбрасывают хранилище целиком (`resetStorage`); два пути закрытия окна (шаг 57) и семантика очереди зеркалятся в `test/testing/memory_local_storage.dart` и `MergeLocalStorage`; тесты дублируются на Isar («partial window», A1–A7) и стабе (B) | 18 |
| Device-e2e знакомства | идёт на in-memory `MemoryLocalStorage` из `acquaintance_e2e_body.dart`, не на IsarStorage; фиксы семантики очереди истории зеркалить и туда, и в `isar_storage.dart` (rename домена не доезжал до второй стороны) | 18 |
| Widget-тесты: кириллица | квадратный тестовый шрифт (глиф = 1em) переполняет `Row` — ширина экрана 800 + `textScaleFactorTestValue = 0.75` | 18 «Widget-тесты» |
| Widget-тесты: локаль | локаль раннера en-US — для тапа по подписи из ARB `localesTestValue = const [Locale('ru')]` | 18 |
| Widget-тесты: fake-таймеры | `await Future.delayed(Duration.zero)` ДО первого pump висит до 10-минутного `TimeoutException` — укладку делать синхронной записью в поле фейка; после первого pump — безопасно | 18 |
| Widget-тесты: навигация | после `setNewRoutePath`/`replaceNavigationStack`/`pushNamed` — `pumpAndSettle()`; `navStack.last.path` — корень (`'/tasklist'`), id — в `args['id']`; страницы-лямбды `(Repository r, {String? id})`; стаб `LocalStorage` — перекрыть `getImage` | 18 |
| Widget-тесты: живая страница | `getModel` зовёт `postponeSync` → полный `await repo.init()`; завершать прогоном ≥5 с фейкового времени (FakeAsync invariant); `AnimationController` — явные `pump()`; жизненный цикл — допустимыми цепочками `hidden → inactive → resumed`; `autofocus` только новой безымянной задаче | 18 |
| `Repository.myId` при чтении | падает в персистентный `getUserId()` — `expect(repo.myId, isNull)` после логаута верен только в plain `test()`; контракт выхода проверять по стеку делегата | 18 |
| Сиды | `test/testing/demo_graph.dart` строит граф теми же копиями (`shareState`, `busyCopy`, `exposeProfiles`); чужие `User`-модели в `Domain.children` не класть | 18 |
| Patrol | пара `patrol 4.12.0`/`patrol_cli 4.10.0` запинена; нативная часть — 4 строки в `build.gradle` + `MainActivityTest.java`; POST_NOTIFICATIONS — `UiAutomation`-грант ЦЕЛЕВОМУ пакету (`getTargetContext()`) после per-test `pm clear`; `pumpAndSettle` не завершается (Lottie, пульс) — `$.pump` + `waitUntilVisible`; `enterText` снимает фокус — `hideKeyboard: false` для IME-сабмита; задачи — в `TaskList.tasks`; чип исполнителя появляется после входа партнёра; карточка ниже первого экрана — `scrollTo()` | 05 «Patrol-тесты» |
| Клин SwiftShader (CI) | тотальный фриз эмулятора на кадре таймлайна (#195, шаг 128) — среда, не код: тотальная тишина logcat → rerun оправдан; фикс `EnableImpeller=false` в debug-манифесте | 05 «Patrol-тесты» |
| Гонка POST_NOTIFICATIONS (e2e-android) | системный диалог пересоздаёт `MainActivity` и убивает изолят (16.12, #116): логин без `onLoggedIn`, прогрев install + `pm grant` + sleep 15, force-stop перед ретраем; репортер `github` буферизует print (`--reporter expanded`); `--timeout` не действует на `LiveTestWidgetsFlutterBinding`; `include-hidden-files: true` для `.dart_tool/` | 05 «CI/мерж…: детали» |
| Эмуляторы: харнесс | порты/namespace `tool/emulator_env.sh`, `EMULATOR_PORT_OFFSET`, `wait_for_own_emulator`, `assert_emulator_ports_free`, гашение по PID (не `pkill -f`); REST `Authorization: Bearer` = владелец (токены — через `?auth=`); правила пушатся REST `/.settings/rules.json`; firebase-tools 15.40.0 + JDK 21 (16.x — JDK 25); тест с User-моделью входит под её id (`signInAs`), два «устройства» — два Firebase-приложения, `Repository.instance` актёра; web-раннеры требуют маркер «tests passed»; cache-buster `_b=N` на каждый REST GET из chrome | 05 «Эмуляторы» |
| Изар в `flutter test` | нативный бинарник `test/isar_*`/`libisar_*`, `Isar.initialize` в `setUpAll`, закрытие БД в `tearDownAll` | 05 «Тесты» |

**Синк, профиль, реестры** (`15`; принципы — `01` «Принцип local-first»; UI индикатора и баннеров — `11`)

| Тема / грабли | Суть (одной строкой) | Читать |
|---|---|---|
| Изоляция частичной отправки (57) | окно истории трёхслотовое (`cur`/`base`/`pend`); при замке схемы отправляемые кластеры уходят `partial: true` — `confirmHistoryQueueHead(ids пачки)`; откат восстанавливает `oldItems ∩ пачка`; guard кросс-ссылок `_blockedByLockedRef` (`me` с `domainsIds` на залоченный домен — hold целиком); `home-unavailable` → `partialHome`; инварианты I1–I11, сценарии S1–S13 (дизайн 57) | 15 |
| Стабилизация слоя синка (56) | фазы `_syncDeletionsPhase/_syncWritePhase/_syncIncomingPhase`; чистый `planSyncWindow` (`sync_window.dart`); `_closeHistoryWindow({partial, ids})`; guard смотрит победителя пачки; success-path I5/R6; фаззинг `sync_fuzz_test.dart` | 15 |
| Контракт транспорта | `saveItems`/`deleteItems` возвращают число только после ответа сервера; нет сети/аккаунта → `RemoteStorageUnavailable` (`Sync deferred (<code>)`, пачка в очереди); `permission-denied` у авторизованного → `RemoteStorageWriteCollision` (откат); `saveRaw` без пользователя — `false`; completion SDK — не подтверждение (`isReady`); реализовано во всех четырёх транспортах (Supabase — `.lt`, Firestore — runTransaction + внешний таймаут) | 15 |
| Сессия транспорта персистентна | Firebase Auth переживает выход: `RemoteStorage.authLogin` — личность, доказанная в процессе; `isReady`/`_ensureWritable`/`_write*` требуют её; `_authenticatePendingStorages` переавторизует чужую сессию; `myId = null` → `signOut` всех хранилищ + забыть watch-подписки и `_registryStorageKeys` | 15 |
| `initUnconfigured` | транспорт без dart-define/ключа не валит логин (skip как disabled); сброс флага — ПЕРВОЙ строкой init на каждом пути; настоящий отказ — `success = false`; новый транспорт обязан (прод-баг #117) | 15 |
| Очередь сама не отправляется | таймер одноразовый; будят `RemoteStorage.connection`, `connectivity_plus`, `onResume` → `wakeRemoteStorages()`; ретраи `stale-local-registry` 5 с, серверные 30 с, офлайн-бэкофф 5→10→20→40→60 с; перед офлайн-ретраем `goOnline()` + listen-проба `models/__connection_probe__` (`.info/connected` на OEM молчит 6–10+ мин); `deleteModel` убирает правку из очереди; 65s idle-relogin e2e за гейтом `E2E_IDLE_RELOGIN=1` | 15 |
| Сверка реестров | `_reconcileRegistries` под мьютексом при `isReady`: реестра нет на сервере / голова впереди → `replaceRegistry` + `_requeueCluster` (по `children` и `TaskList.tasks`, без воскрешения `outgoingDeletes`); реестр только на сервере → принимается; ошибка чтения = отмена сверки (`canReadRegistries`); непустой неподключённый `storageKey` — пропуск | 15 |
| Коллизия первой записи контейнера | `_classifyCollision`: удалённый впереди → ребейз, головы равны → отказ с откатом, позади/нет → сверка без отката (`RemoteStorageUnavailable('stale-local-registry')`); откатанная пачка не порождает push-инты; удаление, отвергнутое правилами, локально не трогаем (`_accessDeniedCallback`) | 15 |
| Сигнал блокировки синка | `addSyncBlockedListener`/`syncBlockedCode`: `not-authenticated` при живом соединении, один раз при переходе, `null` после подтверждённого цикла; офлайн/серверные коды не сообщаются; UI — `HomePage` MaterialBanner, перед показом `clearMaterialBanners()`; ошибка слушателя глотается. Приоритеты баннеров — `11` | 15 |
| Типизированные выборки | `getItems<T>` на Isar — слепой каст по `json['type']`, на `MemoryLocalStorage` — `is T`: бага на стабе невидима; легаси-ссылки `me.children` читать `getItems<Model>` + `is` (иначе TypeError ронял ВЕСЬ цикл синка — регресс 01.01.2027, PR #228) | 15 |
| `Repository.me` | кеш `_cachedMe`, `_adoptMeIfMine` переносит настройки/`secrets`; ссылку на `me` не держать долго — брать `_repo.me` в момент использования | 15 |
| Офлайн-первый логин | несуществующий аккаунт = `invalid-credential`, не `user-not-found`; поздняя регистрация пересохраняет модель; `_authenticateStorage` понимает типизированные исключения и строковые коды | 15 |
| Логин: очередь и пуши | `createUserRemoteStorages` всегда ставит `me` в очередь; `PushNotificationService.initOnLogin` — из `_finishLoginSetup` во всех трёх ветках | 15 |
| Имя контакта / заголовок приглашения | из `me.name` отправителя: пустое имя → «Знакомство с » и контакт с пустым именем | 15 |
| Голова реестра на транспорте | скаляр `registries/$rid/lastIdx` (ключ `limitToLast` ≠ индекс — прод 17.12, ложный ahead); `readRegistry` адресно; `getRegistry(id:)` фильтрует по id; `replaceRegistry` не принимает чужой контейнер; сверка проверяет `metadata.parentId`; подписки Firebase в `runZonedGuarded`; пустые id не доходят до транспорта | 15 |
| Tombstones list-полей | `_buildMapDeletions` по `ModelFactory.jsonListPaths` (`participantsIds` и др.): без tombstone ушедший элемент возвращался с сервера (участник-фантом) | 15 |
| Домашнее хранилище (40) | `me.storageKey` явный и непустой (`applyHomeStorage`, `User.defaultSettings()` — RTDB `closers-cd24f`); `homeStorage()`/`homeStorageKeyOrEmpty()`; «дом» не подключён → записи кластера пропускаются, `home-unavailable`; миграция «дома» в v1 запрещена | 15 |
| `attemptLogin` | `LoginOutcome` (успех / неверный ID или секрет / недоступно / не настроено в сборке), экран показывает каждый исход; `tryLogin` — обёртка `_runLogin` → `bool` | 15 |
| Каталог хранилищ (40) | `Repository.homeStorageCatalog`: в пикер «дома» — только транспорты с контракт-тестами и проверенной моделью доступа (v1 — RTDB; Appwrite/Supabase показываются недействующими; Firestore не предлагается) | 15 |
| Отказ записи = откат правок | `_rollbackLastTransaction` + `clearHistoryQueueHead`; `getItems` читает только `historyIdx == 0` — «сохранилось, но не видно»: `logcat \| grep -i flutter` на permission-denied | 15 |
| Перезапущенное устройство | несинхронённые правки живут в очереди ИСТОРИИ, не в `outgoingChanges`; до remote их доставляет сверка реестров — поллить появление модели в remote | 15 |
| Подписка реестров после отказа | `onError`/`onDone` снимают её и сбрасывают `_watchedIdsByStorage` этого хранилища; следующий `updateRegistryWatches()` переустанавливает | 15 |
| Реестр контейнера для подписок | поле модели, при пустом — строки реестра по `parentId` (`_watchRegistryIdOf`); field-only выборка роняла подписки (прод, шаг 37); стабы зеркалят `getRegistry(parentId:)` | 15 |
| `FirebaseStorage.connection` | поток состояния: подписчик сразу получает текущее значение (broadcast терял первое) | 15 |
| Готовность по-хранилищно | один неготовый транспорт не глушит чтение/подписки других; `RemoteRead {items, answered, failed}`, `syncedThisTime`, дочитывание `incomingSyncIds` после `_onRemoteConnected`; `_storagesReady` — только для сверки | 15 |
| Анонимные чтения | `isReady`; подписки реестров только под готовым аккаунтом; `getItems` не подписывается на модели (регресс auth-e2e 8/10) | 15 |
| Стабы тестов зеркалят Isar | inline `MemoryLocalStorage` collaboration-сюта без очереди истории теряет tombstones map-полей; нужен стаб с очередью (`test/testing/memory_local_storage.dart`) или `MergeLocalStorage`; R2: no-op по умолчанию маскирует отсутствие зеркала | 15 |

**Схема данных** (`15` «Схема данных»; принцип — `01` «Эволюция схемы данных»)

| Тема / грабли | Суть (одной строкой) | Читать |
|---|---|---|
| Раннер миграций | `runDataMigrations` в `Repository.init()` до сети и таймера, никогда не бросает; `kDataMigrations` (версии с 1 без дыр), `kCurrentDataVersion`; журнал `schema.data_migrations` в OperationalBox; «нет журнала — нет миграций»; контракт миграции | 15 |
| Аддитивность + дочитывание | новое поле необязательно, новый тип старый клиент пропускает; при смене `kAppVersion` (`schema.refetch_last_app_version`) одноразовый `_refetchSkippedModels` (D11) дочитывает пропущенное; переименование/удаление/смена смысла — миграция на устройстве | 15 |
| Замок схемы (10) | маркер `schema/version` в корне каждого хранилища, `kStorageProtocolVersion` — версия КОНТРАКТА; читается до первой записи и подписок; «слишком новое» → пауза + баннер `schema-too-new`, отправляемые уходят частичным окном; без маркера = легаси (поднимается лениво через saveRaw); правила узла: ≥ 1, не ниже, без удаления, потолок в `.write` (DoS-ревью #199); не-RTDB — «без замка»; подъём версии — деплой-акт (`05` «Подъём версии контракта хранилища») | 15 |
| Isar на web | `no such index` при смене схемы; упавший open оставляет коннект — `deleteDatabase` блокируется; рабочий путь: флаг в sessionStorage → `deleteDatabase` → `reload()`; вне web — guard'ы `_ready`; `web_idb_web.dart`/`web_idb_stub.dart` (`package:web` ломает VM-тесты) | 15 |

**Правила RTDB, знакомства, приглашения** (`17`; процесс изменения/деплоя правил — `05` «Правила удаленных хранилищ»)

| Тема / грабли | Суть (одной строкой) | Читать |
|---|---|---|
| Правила ≠ схема (22) | кодируют доступ и форму конверта, не типы: единственное имя `'User'` (граница владения); `type` — строка до 64 символов, класс по `registryId`, четыре замороженные link-карты; тип неизменяем в одной записи («ретайп-в-скрытие»), исключение — сквот; известные ограничения `*_known_limitation` (T2/T6); что требует/не требует деплоя правил | 17 |
| Доступ по путям | корень закрыт (31.12.2026); `models/$mid`, `registries/$rid` — любой аккаунт приложения, форму проверяет `.validate`; User-модель — только владелец; `push_tokens/<uid>`, `notification_rules/<uid>` — владелец; `push_intents/<uuid>` — пишут авторизованные, читает релей; `invitations/<id>` — автор/адресат/участники по данным в базе; `.info/connected` анонимно | 17 |
| Грабли правил | `.write` дочернего не ограничивает при истинном `.write` родителя; `newData` узла — итоговое состояние; при удалении тип из `data`; `.validate` не проверяется при `null`; приглашения писать слиянием без `approvals` (`saveRaw(merge: true)`), голос — дочерним путём; лишняя скобка → эмулятор молча fallback на permissive | 17 |
| Отрицание «чужой пишет User» | доказывается только полноценной пачкой (модель + транзакция реестра) — голая запись поля контейнера отвергается `.validate` и у владельца | 17 |
| Что осталось открытым | чтение чужих User-моделей (ужесточение вместе с проекциями); стирание голосов и строгий кворум приглашений — за серверной частью; `vote_erasure_known_limitation` в матрице | 17 |
| Приглашение в домен: правила | индекс `by-domain/$did/$iid` — читают участники, пишет и удаляет автор; копия в инбокс — любой участник при `approved` канонической записи; участие автора проверяет клиент | 17 |
| Знакомства: контакты | `ContactList.contactList` хранит ID Contact-моделей (`Contact = {userId, name}`), UI читает `getModels<Contact>`; `_addContact` создаёт Contact через `linkTo`; правила типов больше нет — сторож `firebase_rules_test` | 17 |
| QR-payload знакомства | `join.html?d=<base64url(json)>` без padding; json `{type:'acquaintance', userId, name, storageKey, storageInstance}` (прод — `closers-cd24f`); парсер принимает https-URL, `kinnee://join?d=` и голый payload | 17 |
| domainJoin: две копии | канон `invitations/<id>` + копия в инбоксе `by-user/<uid>/<id>`; статус дублируется (`_syncInboxStatus`), иначе приглашение обрабатывается заново на каждый тап (prod: POCO, 6 domainJoin); guard идемпотентности — любой не-pending статус; после кворума `approved` | 17 |
| domainJoin только для нового домена | `createMutualDomain` возвращает `(domain:, created:)` — слать только при `created` (дубликат `1638dbf8` в домен `1309a8e1`, ферма 20.12.2026) | 17 |
| Легаси-приглашения без `id` | `readRawPrefix` подставляет id из ключа (`withRemoteChildId`) — иначе `Rejected unsafe invitation path` и дубль domainJoin | 17 |
| Дедуп `createMutualDomain` | через `_addContact`: ранний `return existing` оставлял экран «Контакты» пустым | 17 |
| Списки RTDB — словари | `{id: ''}` нормализуются до `fromJson` по `jsonListPaths`; симптом пропуска — `'_Map' is not a subtype of 'Iterable'` из `getItem`; забытая декларация роняет `model_json_shape_test`, не прод | 17 |
| `No domain found for Invitation` | нормальный шум (модель без родителя-домена не маршрутизируется в remote); инбокс проверять по `by-user/<uid>/<id>/status` | 17 |
| Пуш-инты | `PushIntentPublisher` — только для задач (`task_assigned`/`task_completed`); приглашения, контакты, домены пуши не порождают | 17 |
| Приглашение в домен (30) | два пути domainJoin; статусы `pending → approved → accepted/declined`, `canceled`; форма записи (`title`/`description`/`inviteeName` — снимки, легаси по пустому `description`); истина — каноническая запись, копия обновляется `refreshOutgoingInvitations`; само-регистрация создателя в `participantsIds`; «Принять» одной пачкой `saveModels([domain', me])`; дубль на пару не создаётся, повтор после declined/canceled — новая запись; невысланное откатывается целиком | 17 |

**Экспонирование, захват, mesh, холодная копия**

| Тема / грабли | Суть (одной строкой) | Читать |
|---|---|---|
| Экспонирование | копии пишутся только для своих оригиналов; чужую `User`-модель не читать — `Exposition.profileCard` (симптом: пустые имена); id копии детерминированный, случайные запрещены; «Занят» — не событие (новые обработчики `Task`/`TimelineEvent` тоже пропускают); копию в домен — только НОВЫМ экземпляром домена (копия в очереди без ребёнка → бесконечный retry); отправляемый контейнер обязан нести `registryId` (синк ставит после `_buildTransactions`); известный `registryId` переиспользуется, кроме `_registriesMissingOnServer`; зонд `saveItems` для permission-denied; логи `Exposition: ...`, `test/exposition_test.dart` | 01 «Экспонирование» |
| Захват мыслей (16) | мысль — модель общего конвейера в `ThoughtInbox` личного домена (`ensurePersonalDomain`, контейнер `ThoughtInbox.idFor` — Uuid v5; гонка первых захватов даёт два домена); маркеры `kind:atMs` — списки только строками; аудио — НЕ модель (`thoughts/<id>.wav`, WAV 16 кГц/mono/16 бит, `WavHeader.fixSizes`, «Исходник недоступен» — производное UI); владение полями (конвейер/пользователь/захват); `recording` → `raw_audio`, дубль < 500 мс молча отбрасывается, потолок 10 мин; прерывание = финализировать (`endReason`, `ThoughtRecovery.run()`); **рекордеру — АБСОЛЮТНЫЙ путь**, `VoiceOutcome`; жест 300 мс в кнопке, `HitTestBehavior.opaque` на нижнем `Listener`, дуги 70°, отпускание = сохранить; оверлей через `MaterialApp.builder` — Material-предок для Text, кламп якоря, скрим `AbsorbPointer`; каркас `NavTabs.capture`, «Мастерская» `/workshop`; `just_audio` + гвард `ThoughtPlayer.supported`; приватность — RG1 | 16 |
| Mesh (51) | канал доставки конвертов, НЕ `RemoteStorage` (вне `_remoteStorages`, индикатор синка не меняет); «доставлено пиром» ≠ «подтверждено»; жизненный цикл D10 (`mesh.enabled` выкл = no-op, ключи в per-user секретах); релея по головам, подтверждённым облаком; пересылка `forwardPendingEdits` по пирно (правила 2.5: дедуп по ref, эхо, 3-way, терминальные решения); снятие эха (правило 8); `notifyPendingChangesFromMesh`; проверки вместо правил (D8, v1 — только свои устройства); диплинк `kinnee://meshPair` → `/meshPair`; ферма-грабли (самоприём маяка, эфемерный порт, JIT 5.5 с, `dart:developer.log` вне logcat, aviation+Wi-Fi не изолирует, диалог через navigatorKey); сопряжение QR + подтверждение (D6) | 01 «Mesh (p2p)» |
| Холодная копия (RFC #211) | `lib/repository/cold/` + `ColdBlobProvider` (WebDAV/S3/файл), НЕ `RemoteStorage` и не MeshStorage; инварианты I1–I9; формат `KCB1` (zlib, детерминированный nonce, CAS `cas/ab/<hash>.blob`); ключи MK / фраза (Argon2id, PBKDF2) / recovery key, HKDF; `CloudAccountMeta`/`ColdStorageEntry` — op-items, синком не ездят; read-примитивы `forEachCurrentModel`/`readRegistryTail`/`historyWindowIds`; `OperationalBox` — upsert по name (PR-2 #240); манифест v1 (коммутативное слияние) | 01 «Холодная копия» |
| Таймлайн | каноническая семантика видимости (личный — свои задачи; домена — все задачи всем, полными карточками), маска «Занят», три состояния дела, `Task.withExecutor`; слои и `TimelineState.revision` — §8 | 10 |
| Навигация | `AppNavigatorState` переопределяет только `pushNamed`/`pushReplacementNamed`/`pushNamedAndRemoveUntil`; зарегистрированный маршрут приоритетнее эвристики «последний сегмент = id» — §4; каркас и история переходов — `04` | 04 |

## 4. Правила правки кода

- Модели данных → `lib/repository/models/` (новый файл — `part of 'models.dart'`, см. `user.dart`, `task.dart`).
- Работа с хранилищами/синхронизация → `lib/repository/repository/repository.dart`.
- Локальное хранилище → `lib/local_storage/` (интерфейс `local_storage.dart`, реализация `isar/`).
- Удалённое хранилище → `lib/remote_storage/` (интерфейс `remote_storage.dart`, реализация `firebase_realtime_database.dart`).
- Бизнес-логика (BLoC) → `lib/state/<feature>/<feature>.dart`, регистрируется в `lib/state/state.dart`.
- Экраны → `lib/ui/pages/`, общие виджеты → `lib/ui/widgets/`, экспорт — в `lib/ui/ui.dart`.
- Роутинг/маршруты → добавлять страницу в таблицу `routes` в `lib/app.dart`. Каркас (нижний бар вкладок, реестр `NavTabs`) — `lib/ui/app_shell.dart`; история переходов с веткой «вперёд» (курсор, метки вкладок, `openExternalEntry`, выход) — `lib/ui/navigation.dart`, принцип — `docs/ai/04-navigation.md` («Каркас и история переходов»).
- **AppNavigatorState переопределяет pushNamed/pushReplacementNamed/pushNamedAndRemoveUntil** — прочие штатные методы NavigatorState (`popAndPushNamed` и прочие `*_until`) не переопределены и в router-режиме (`pages:` без `onGenerateRoute`) кидают null-check в `_routeNamed`; стектрейс `_routeNamed` — признак такого вызова, стек менять через `replaceNavigationStack` (регресс — `test/app_navigator_logout_test.dart`). С шага 32 у `AppNavigatorState` есть и API истории (`historyBack/Forward`, `selectNavTab`, `logout`) — выход через `logout()`, он стирает историю и ветку «вперёд».
- **Вложенные пути: зарегистрированный маршрут приоритетнее эвристики «последний сегмент = id»** (`_parseRouteName`/`_entryFromUri`, фикс 30.12 — серый экран mesh-страницы PR 3): pushNamed('/settings/mesh') НЕ сворачивается в ('/settings', {id}), иначе страница без параметра id падает NoSuchMethodError'ом; свёртка остаётся для незарегистрированных вложенных путей (диплинки '/tasklist/<id>'). Новый вложенный маршрут — просто регистрируй в таблице routes. Stale-записи истории со «старыми» аргументами заживляются сборкой без аргументов (`_buildPage`, NoSuchMethodError → fallback) — тесты `test/navigation_registered_nested_path_test.dart`.
- **Таймаут задачи старта не разлогинивает** (`SplashScreen.stackAfterStart`): сплэш ждёт `locateUser` ≤ 30 с; при таймауте/ошибке локальный пользователь (`myId != null`) входит по сохранённому стеку или на «Сводку», логин - только без локального пользователя. Раньше таймаут отдавал логин: на медленной сети `Repository.init()` (сетевая инициализация хранилищ) не укладывался - «сплэш завис 30 с → логин» при целом `userId` в Isar (Fold 7, test7). В widget-тестах сплэша анимация пакета доигрывает только КАДРОМ: длинный `pump` одним кадром стартует задачу старта в его конце (тесты - `test/e2e/splash_restored_stack_test.dart`).
- Локализация → строки в `lib/ui/l10n/app_en.arb` и `app_ru.arb`.
- **`DateFormat` вне таймлайна — сам вызывает `initializeDateFormatting(locale)`**
  (`package:intl/date_symbol_data_local.dart`, образец — `week_strip.dart`):
  данные локалей intl грузит первым построенный таймлайн, любой другой экран
  с `DateFormat` (метки дедлайнов в списке задач, `taskDueLabel`), открытый
  до таймлайна, падает `LocaleDataException` (шаг 33).
- **Никаких хардкодов видимых пользователю строк поверх локали** (fallback-заголовки
  уведомлений, имена Android-каналов, действия): только ARB + `flutter gen-l10n`.
  Вне виджетов (сервисы, фоновая изоляция) локаль выбирается по
  `PlatformDispatcher.instance.locale` с тем же фолбэком на en, что в
  `MaterialApp.localeResolutionCallback` (см. `PushNotificationService.stringsFor`).
- **Легаси-названия не упоминать даже в комментариях** (старое имя приложения,
  старые id каналов/пакетов/deeplink). В коде старый идентификатор допустим только
  там, где без него не работает очистка legacy (например, удаление старого канала
  уведомлений), без пояснений со старым именем.
- **Специфика хранилища не просачивается в модели, а транспорт не знает имён полей
  моделей**: `fromJson` принимает только списки; всё, что специфично для RTDB
  (списки-словари `{id: ''}`, подстановка `id` из ключа узла), живет в
  `lib/remote_storage/firebase_realtime_database.dart` (`normalizeRemoteLists`,
  `withRemoteChildId`). **Какие пути JSON — списки, объявляет слой моделей**:
  `static const jsonListPaths` у класса модели (вложенные — через `.`, примесь
  вносит своё, наследники берут у базового класса), фабрика
  `ModelFactory(fromJson, jsonListPaths)` (`RemoteStorage.models`) отдаёт перечень
  транспорту; для реестра — `Transaction.jsonListPaths`. Новое list-поле: объявить
  у модели; новый тип — фабрика + фикстура в `test/model_json_shape_test.dart`
  (сверяет декларацию с `toJson()` фикстуры). Перечня имён полей в транспорте
  быть не должно.
- **Общая логика не зашивает типы моделей и цепочки родителей**: поиск предка -
  `Repository.ancestorIdOf<T>` / `findAncestor<T>` (любая глубина вложенности);
  семантика событий по типу модели - через реестр интерпретаторов
  (`PushIntentPublisher.registerInterpreter`), а не `is`-проверки в общем цикле.
- **`User.link(to: Domain)` (override) кладет домен ТОЛЬКО в `domainsIds`,
  `children` не трогает** (обычный `Model.link` - в children): при ручной сборке
  домена не дублируйте явный `domainsIds.add` рядом с `link(to:)`, при приеме
  чужих кластеров (слияние временного пользователя, шаг 52) домены кладутся в
  `domainsIds`, списки задач - в `children` (`me.linkTo(list)` идет через
  базовый `Model.linkTo`).
- **Слияние учёток (`Repository.mergeLocalUserData`, шаг 52) не знает конкретных
  моделей** — всё объявлено на слое моделей: `Model.isUserCluster` (Domain, TaskList),
  `Model.clusterCopy(owner:, previous:)` (копия кластера с перепривязанным родителем),
  `Model.rebindUserRefs(fromId, toId)` (копия со ссылками на пользователя: у домена —
  автор и участие, у задачи — автор, исполнитель, участники, у события «+» — участники;
  копии экспонирования не перепривязываются), `User.ownedModelIds` / `User.ownsModel`.
  Обход кластера — по `children` и `Model.clusterLinkedIds`, без is-проверок. Иначе
  задача, назначенная временному, остаётся «чужой» для вошедшего — личный день её
  прячет (user-scenario #190). Повторный вызов (предложение слияния появляется снова:
  модель временного не тронута) дозавязывает кластеры, слитые прежней версией кода
  без перепривязки (`me` при этом не пишется). Новый кластер-контейнер = объявить все
  три члена; новая модель со ссылками на пользователя — `rebindUserIds` для её списков.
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
- `docs/ai/11-ui-background-work.md` — принципы отображения фоновой сетевой работы (сигналы `SyncActivity`/`pendingChangesCount`, амбиентный индикатор, метки «не подтверждено»); при работе с индикатором синка и статусами в UI — читать его.
- `docs/ai/12-rfc-registry.md` — реестр архитектурных решений (RFC): один RFC = один GitHub-issue с меткой `rfc`; перед проектной работой сверяться с реестром, крупные решения оформлять по конвенции из файла.
- `docs/ai/13-appwrite-setup.md` — настройка Appwrite для `AppwriteStorage` (`lib/remote_storage/appwrite.dart`): проект, таблицы TablesDB, Realtime, коллизии, ограничения транспорта.
- `docs/ai/14-user-scenario-registry.md` — реестр живых прогонов; конвенция user-scenario: один прогон = один GitHub-issue с меткой `user-scenario` (устройства/сборка/шаги/наблюдения чек-боксами, находки → номера шагов роадмапа).
- `docs/ai/15-sync-gotchas.md` — синк и профиль (прод-аудит 15.12), очередь/реестры/готовность транспорта, изоляция частичной отправки (57), стабилизация (56), домашнее хранилище и каталог, стабы тестов, зеркалящие Isar, схема данных (раннер миграций, замок схемы, Isar на web): грабли и контракты.
- `docs/ai/16-capture.md` — захват мыслей (шаг 16): решения и грабли (личный домен, маркеры, аудио, рекордер, жесты, оверлей, каркас, приватность).
- `docs/ai/17-rtdb-rules.md` — правила RTDB (доступ по путям, конверт без типов, грабли правил), знакомства и контакты, приглашение в существующий домен (шаг 30).
- `docs/ai/18-test-gotchas.md` — грабли написания тестов: моки, история очереди, device-e2e знакомства, widget-тесты (кириллица, локаль, fake-таймеры, навигация, живой Repository), сиды.
- Ритуал docs: после каждого ручного прогона на устройствах оркестратор записывает user-scenario issue (конвенция — `docs/ai/14-user-scenario-registry.md`, реестр стартует с issue #155).

## 7. Доменные термины

- `Model` — базовый класс всех сущностей (`id`, `children`/`parents`-связи, `sync`).
- `Domain`, `User`, `Task`, `TimelineEvent` — конкретные модели, наследники `Model`.
- `ContextStateNode` (и `FatigueState` и т.п.) — статус пользователя; расшаривается в домены маскированной копией.
- `Exposition` / `MemberProfile` — механизм экспонирования (маскированные копии моих моделей в общие домены) и копия профиля участника в домене (см. `docs/ai/01-architecture.md`, «Экспонирование»).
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
