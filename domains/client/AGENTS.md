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
  строки прошлых тестов на других индексах искажают семантику очереди. Два пути
  закрытия окна (шаг 57): полный `clearHistoryQueueHead()` (все модели, H += 1) и
  по-модельный `confirmHistoryQueueHead(ids)` (частичная отправка) — семантика очереди
  обязана зеркалиться в `test/testing/memory_local_storage.dart` и `MergeLocalStorage`;
  тесты дублируются на реальном Isar (группа «partial window», A1–A7) и на стабе
  (`test/memory_local_storage_test.dart`, B).
- Device-e2e знакомства (`tool/run_acquaintance_e2e.sh` → `integration_test/acquaintance_e2e_body.dart`)
  работает НЕ на IsarStorage, а на in-memory заглушке `MemoryLocalStorage` из
  `acquaintance_e2e_body.dart`. Фиксы семантики очереди истории (база для 3-way ребейза:
  снимок состояния ДО изменения, неразрушающее чтение до `clearHistoryQueueHead`)
  нужно зеркалить и туда, и в `isar_storage.dart` — рассинхрон маскирует баги
  (rename домена не доезжал до второй стороны, хотя Isar-версия уже была исправлена).
- Гонка POST_NOTIFICATIONS в e2e-android (диагностика 16.12, зависание без единой
  строки тестов, 2 красных прогона #116): свежеустановленный пакет без granted
  права на первом `requestNotificationsPermission()` (после логина в create_buttons-сьюте)
  получает системный диалог, PermissionController обновляет права uid и Android
  ПЕРЕСОЗДАЁТ `MainActivity` (`wm_relaunch_activity`) — FlutterEngine с тестовым
  изолятом погибает, ни у одной стороны нет таймаута. Фиксы: в тесте логин без
  `onLoggedIn` (пуш-инициализация не запускается), в `run_auth_e2e_tests.sh` прогрев
  install + `pm grant POST_NOTIFICATIONS` + sleep 15 до первого прогона, force-stop
  перед ретраем. В CI репортер `github` буферизует print до конца теста: строки
  `NN:NN +N` не печатаются вовсе — watchdog харнесса по ним в CI не сработает
  (`--reporter expanded` исправляет); `--timeout` не действует на
  LiveTestWidgetsFlutterBinding (`defaultTestTimeout = Timeout.none`). Диагностику
  из скрытого `.dart_tool/` не выгрузить без `include-hidden-files: true` в
  upload-artifact@v4.
- Стиль: `flutter_test`, `group('...', () { test('...', () async {...}); });`.
- Patrol-тесты (`patrol_test/`, шаг 38) — UI-сценарии с нативными взаимодействиями
  (шторка, нативные диалоги): селекторы только по `Key` из `lib/ui/keys.dart`,
  пара `patrol 4.12.0`/`patrol_cli 4.10.0` запинена (рассинхрон роняет сборку),
  нативная часть Android — 4 строки в `android/app/build.gradle` + `MainActivityTest.java`
  (оркестратор и PatrolJUnitRunner — только androidTest, публикуемый APK не меняется);
  POST_NOTIFICATIONS выдается `UiAutomation`-грантом в `runDartTest` **целевому
  пакету** (`getTargetContext()`, не `getContext()` — тот дает пакет тестов) после
  per-test `pm clear` оркестратора: живой диалог пересоздает `MainActivity` и убивает
  изолят, а грант из `@Parameters`/adb стирается (плюс повторный
  `requestNotificationsPermission` под свежим грантом зависает — продукт запрашивает
  право только при `areNotificationsEnabled() == false`). Запуск —
  `tool/run_patrol_smoke.sh` / `make patrol-smoke` (прод-бэкенд, свежие аккаунты),
  CI — джоба `patrol-test`.
- Patrol-грабли: `pumpAndSettle` не завершается на Lottie-сплэше и пульсе подсветки —
  `$.pump(...)` + `waitUntilVisible`; `enterText` по умолчанию снимает фокус
  (`hideKeyboard: true`) — для полей с сабмитом по IME action вводить с
  `hideKeyboard: false`, иначе `receiveAction` молча отбрасывается (PatrolBinding
  не регистрирует testTextInput); задачи списка — в карте `TaskList.tasks` (не
  children); чип исполнителя в шторке строится из MemberProfile партнёра — она
  появляется только после его входа в домен; карточка ниже первого экрана ListView
  не hit-testable — `scrollTo()` перед тапом. Детали — `docs/ai/05-build.md`,
  «Patrol-тесты».
- Тотальный фриз CI-эмулятора на шаге «tap timeline после relogin» (visibility
  #195, шаг 128; декабрь 2026) — НЕ регресс кода: Impeller (OpenGLES) поверх
  SwiftShader клинит qemu хоста на кадре таймлайна (logcat гостя замолкает
  ЦЕЛИКОМ, «Successful: 0 / Failed: 0», при kill segfault). Краснели и докс-PR,
  на том же дереве бывали зелёные. Диагностика: грепать логкат артефакта на
  тотальную тишину в момент шага — тогда это среда, rerun оправдан. Фикс —
  `EnableImpeller=false` в debug-манифесте (тестовые сборки на Skia/GLES,
  release не затронут).
- Новый тест — файл `test/<name>_test.dart`, импорт кода через `package:kinnee/...`.
- Widget-тесты с кириллическими подписями: в `flutter test` текст набран квадратным тестовым шрифтом (глиф = 1em), поэтому на ширине телефона подписи переполняют `Row`/`DropdownButton` (`RenderFlex overflowed` — тест падает ещё до expect-ов), хотя на устройстве помещаются. Рабочая пара: ширина экрана 800 + `tester.platformDispatcher.textScaleFactorTestValue = 0.75` (пример — `test/login_sheet_keyboard_test.dart`).
- Widget-тесты, тап по подписи из ARB: локаль раннера по умолчанию en-US — без
  `tester.platformDispatcher.localesTestValue = const [Locale('ru')]` страница
  рендерится с английскими подписями и `find.text('Тёмная')` не находится.
- Widget-тесты и fake-таймеры ДО первого pump: `await` на `Future.delayed(Duration.zero)`
  (любая ветка `FakeLocalStorage.setOperational/setUserSettings` — там `await Future.delayed(Duration.zero)`)
  до первого `tester.pump*` висит вечно до 10-минутного `TimeoutException` биндинга:
  fake_async прокручивает таймеры только в `elapse()` из `binding.pump`, `FakeAsync.run` сам их не
  стреляет (диагностика 25.12.2026, `test/settings_page_test.dart`). Укладку теста делать синхронной
  записью в поле фейка (`storage.operational[key] = ...`, `storage.storedModels[id] = ...`);
  `await` тех же методов ПОСЛЕ первого pump безопасен. Незавершённые файр-энд-форжет записи
  (`repo.myId = ...` внутри — setUserId) — не awaited и не мешают: стрельнут на первом pump.
- Widget-тесты навигации (`AppRouterDelegate` + `MaterialApp.router`, пример — `test/notification_tap_test.dart`): после `setNewRoutePath`/`replaceNavigationStack`/`pushNamed` нужен `tester.pumpAndSettle()` — один `pump()` дерево Navigator'а не обновляет (страничные переходы в нескольких кадрах). Делегат хранит в `navStack` КОРНЕВОЙ маршрут (`'/tasklist'`), а id из вложенного пути (`'/tasklist/<id>'`) живёт в `args['id']` — assert'ы по `navStack.last.path` писать на корень. Синтетические страницы — лямбды-конструкторы вида `(Repository r, {String? id}) => Text('page:$id')`, репозиторий — на стабе `LocalStorage` (в интерфейсе без дефолта только `getImage` — его перекрыть).
- Widget-тесты реальной страницы с живым `Repository`: тёплый тап/навигация требует `late == false`, но руками без таймера синка нельзя — `getModel` всегда зовёт `postponeSync` и роняет тест `LateInitializationError` (`_sync`). Делать полный `await repo.init()` (с `MemoryLocalStorage` и пустыми remote безопасно; `myId` null — remote-ветка пропускается) и завершать тест прогоном ≥5 с фейкового времени: FakeAsync invariant требует истечения ВСЕХ таймеров (отсчёт синка 5 тиков; `_delayedSync` сам себя не перезапускает, отсчёт завершается сам). Повторяющийся `AnimationController` (пульс подсветки) не переживает `pumpAndSettle` — кадры ждать явными `pump()`; окно пульса (`TaskListView._onHighlightTick`) идёт кадрами тикера только на переднем плане и после дотяжки тайла — в тестах состояния жизненного цикла выставляются через `tester.binding.handleAppLifecycleStateChanged` (`inactive` = iOS во время перехода на передний план, кадры идут; `paused` — кадров нет, `pump()` без запланированного кадра дерево не перестраивает; переходы задавать допустимой цепочкой `hidden → inactive → resumed` / `inactive → hidden → paused` — `AppLifecycleListener` в дереве проверяет). `autofocus` у тайлов задач — только новой безымянной задаче (`TaskListTile`): autofocus у каждого тайла давал фокус первой задаче при открытии списка, и `EditableText` прокручивал список к ней (анимация 100 мс), отменяя прыжок к подсвеченной задаче ниже первого экрана.
- `Repository.myId` при ЧТЕНИИ падает в персистентный `getUserId()` локального хранилища (локал-фёрст: выход не стирает локальные данные — комментарий у `_resetRemoteSessions`): в widget-тесте `expect(repo.myId, isNull)` после логаута неверен — async-запись `setUserId` успевает выполниться под `pumpAndSettle`, и геттер возвращает прежнего пользователя. Корректен только в plain `test()` без pump (там нулевой таймер записи не срабатывает — так зелёный nav_shell-тест выхода) или на стабе без записи. Контракт выхода проверять по стеку делегата: `[login]`, `canGoBack/canGoForward` false, страница логина.

### Знакомства и контакты (грабли прод-RTDB)

- `ContactList.contactList` хранит ID **Contact-моделей** (Contact = {userId, name};
  backlink — в `ContactList.link`), а не сырые User ID: UI контактов читает
  `getModels<Contact>`. `_addContact` (invitations.dart) создает Contact через
  `linkTo` и линкует новый список к пользователю — иначе ContactListBloc его не находит.
- RTDB-правила (`database/database.rules.json`) типов моделей больше не
  перечисляют (шаг 22, «конверт без типов»): таблица пар «тип родителя ->
  тип ребенка» ушла из правил, пара `ContactList -> Contact` больше не нужна
  в правилах. Сторож: `firebase_rules_test.dart` («правила не называют имён
  типов, кроме 'User'»).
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
- Отказ записи у УХ = откат ЛОКАЛЬНЫХ правок: sync делает
  `_rollbackLastTransaction` + `clearHistoryQueueHead`, а `getItems` читает только
  `historyIdx == 0` (подтвержденное синком состояние) — несинхронизированная модель
  невидима даже локально. Симптом «сохранилось, но не видно» — первым делом
  `logcat | grep -i flutter` на permission-denied.
- QR-payload знакомства: `https://prigodaoleg.github.io/social_mind/join.html?d=<base64url(json)>`
  без padding; json `{type:'acquaintance', userId, name, storageKey, storageInstance}`
  (instance для прода closers-cd24f). Payload можно вводить руками в TextField
  «Данные QR-кода» — парсер принимает и https-URL, и `kinnee://join?d=`, и голый
  payload без URL-обертки (ровно его кладет в `/invitations?d=` диплинк-маппинг;
  до 20.12.2026 голая форма отвергалась — диплинк показывал «QR-код не распознан»).
- domainJoin-приглашение живёт в ДВУХ копиях: каноническая `invitations/<id>` (туда пишут
  статус/голоса `acceptDomainInvitation` и `voteForInvitation`) и копия в инбоксе
  `invitations/by-user/<uid>/<id>` (её читает «Принять входящие знакомства»). Статус
  обязан дублироваться в инбокс (`_syncInboxStatus`), иначе копия остаётся pending и
  каждый тап обрабатывает приглашение заново (prod: POCO, 6 domainJoin). Guard
  идемпотентности — ЛЮБОЙ не-pending статус: после кворума статус `approved`, не `accepted`.
- domainJoin при знакомстве уходит партнёру ТОЛЬКО для реально нового домена
  (`createMutualDomain` возвращает `(domain:, created:)`; ферма 20.12.2026: дедуп-путь
  при повторном принятии слал дубликат pending domainJoin `1638dbf8` в уже знакомый
  домен `1309a8e1`). Нельзя вернуть `createMutualDomain` к простому `Domain` и нельзя
  слать domainJoin без проверки `created`.
- Легаси-приглашения старого клиента лежат без поля `id`: `readRawPrefix` подставляет
  id из ключа узла (`withRemoteChildId`), иначе accept писал статус в пустой путь
  (`Rejected unsafe invitation path`) и слал дубли domainJoin.
- Дедуп в `createMutualDomain` должен проходить через `_addContact`: ранний `return
  existing` ДО контакта оставлял экран «Контакты» пустым при повторном принятии.
- Списки RTDB приходят словарём `{id: ''}` (вложенные после удалений — с числовыми
  ключами): транспорт нормализует их ДО `fromJson` по декларации моделей
  (`ModelFactory.jsonListPaths`), `fromJson` принимает только списки. Забытая
  декларация роняет `test/model_json_shape_test.dart` (фикстура на каждый тип
  фабрики), а не прод. Симптом пропуска — `type '_Map<Object?, Object?>' is not a
  subtype of type 'Iterable<dynamic>'` из `getItem`, модель молча не читается.
- `No domain found for Invitation <id>` в логах — нормальный шум: модель Invitation
  без родителя-домена не маршрутизируется в remote как модель (статусы идут через
  `invitations/*`). Проверять инбокс — по `by-user/<uid>/<id>/status` в RTDB.
- Пуш-интенты публикует `PushIntentPublisher`, и только для задач
  (`task_assigned`/`task_completed`): приглашения, контакты и домены пуши не
  порождают — пустой `push_intents` в сценарии знакомства это норма.

### Захват мыслей (шаг 16)

- **Мысль - обычная модель общего конвейера** (решение 21.12.2026):
  `saveModels`, реестр домена, синк между устройствами; писать мимо слоя
  синка запрещено. Личный по МЕСТУ ХРАНЕНИЯ: `RawThought` лежит в
  контейнере `ThoughtInbox` «Неразобранные мысли» личного домена
  (`Domain.isPersonal: true`, семантика #130 - оригиналы без копий, в
  общий домен не экспонируются). Примесей `Schedulable`/`ContextStateNode`
  у мысли НЕТ - экспонирование и пуш-инты её не видят; сторож -
  `test/capture_privacy_test`.
- **Личный домен** - обычный домен с `isPersonal: true`, участник -
  только владелец, `storageKey: me.storageKey` (+ запись в
  `me.domainStorages` - как `createMutualDomain`). Создаётся при первом
  захвате, если его ещё нет: `Repository.ensurePersonalDomain()`
  (`personal_domain.dart`, part repository.dart) одной пачкой
  [домен, контейнер, child?, me]; последующие захваты - КОПИЯ контейнера
  + мысль (экземпляр из хранилища может стоять в очереди синка - грабля
  «копия в очереди без ребёнка»). `personalDomain()` выбирает домен
  детерминированно по id - гонка первых захватов на двух устройствах
  даёт два личных домена, лишний пользователь удаляет. Контейнер - id
  `ThoughtInbox.idFor(domainId)` (Uuid v5) - на любом устройстве один и
  тот же, не дублируется никогда. Личный домен НЕ приглашается:
  `inviteToDomain` бросает StateError, UI действие не показывает.
- **Маркеры - скалярный список строк `kind:atMs`** (`markers`,
  `jsonListPaths: ['markers']`): транспорт пишет списки ТОЛЬКО строками -
  список объектов в синк-пути без прецедента. Виды branch/important/
  question; `atMs` - таймкод от старта записи (момент входа пальца в
  дугу). Malformed/неизвестный вид - строка остаётся в документе,
  геттер `parsedMarkers` фильтрует (новый вид старого клиента не роняет).
- **Аудио - НЕ модель**: относительный ЛОГИЧЕСКИЙ путь
  `thoughts/<id>.wav` + durationMs/audioBytes/audioSampleRate/audioChannels
  (факт - из заголовка WAV, `WavHeader.parse`; платформа может подменить
  конфиг). Файл - на устройстве записи (IO: Application Support/thoughts;
  web: реестр blob в памяти вкладки - эфемерно, до перезагрузки, D15,
  beforeunload-предупреждение). У чужого устройства исходника нет -
  «Исходник недоступен» = ПРОИЗВОДНОЕ UI
  (`!store.has(audioPath)`), документ чужие устройства не правят
  (иначе перезаписали бы решение устройства записи). WAV PCM 16 кГц /
  mono / 16 бит (вход шага 17 без транскодинга); `WavHeader.fixSizes`
  чинит недописанный при краше заголовок - данные целы (LinearPCM).
- **Владение полями** (ребейз полевой - не пересекать): конвейер -
  `status`/`transcript`/`metaJson`; пользователь - `text`/`markers`/
  ручной `archived`; захват - `source`/`createdAt`/`audio*`/`endReason`/
  `parents` (после остановки не меняются). Писать свежей копией
  (`copyWith`, `getModelNow` перед конвейерной записью).
- **Две записи на голос**: `recording` на старте (оптимистично, локальный
  commit = момент метрики «hold→commit», `CaptureMetrics`, цель < 200 мс),
  `raw_audio` на остановке. Текст - одна запись, сразу `transcribed`.
  Дубль < 500 мс без маркеров отбрасывается МОЛЧА (строка и файл);
  потолок 10 мин - автостоп `endReason: limit`, сигнал на 5-й минуте.
- **Прерывание = финализировать, не терять** (D8): звонок (audio_session
  на Android / `record.onStopped` на iOS) - `endReason: call`;
  сворачивание (`AppLifecycleListener.onPause`) - `background`;
  исключение рекордера - данные > заголовка? сохранить: `failed`; краш -
  `ThoughtRecovery.run()` на старте устройства записи: `recording` с
  файлом > заголовка -> починить заголовок, `raw_audio` + `crash`,
  иначе `failed` + файл вон. `recording` СТАРШЕ потолка на чужом
  устройстве - «Прервано» производным UI, документ не трогать.
- **Рекордеру - АБСОЛЮТНЫЙ путь от хранилища** (`CaptureAudioStore.recordingPath`,
  IO - файл в Application Support/thoughts, каталог создаёт хранилище):
  плагин `record` открывает путь как есть (`RandomAccessFile(path)`,
  `setOutputFile(config.path)`) - без резолва и без создания каталогов.
  Логический `thoughts/<id>.wav` живёт только в модели (D5); переданный
  плагину, он открывается относительно корня процесса → `start failed` на
  устройстве (Fold 7, сборка test7: диалог права был, грант не помогал).
  Web/стаб отвечают `null` - там путь игнорируется. **Отказ старта ≠ отказ в
  праве**: `startVoice` возвращает типизированный исход (`VoiceOutcome`:
  `started`/`permissionDenied`/`startFailed`/`failed`), bloc показывает
  каждый своей строкой - `null` на любой отказ маскировал поломку
  баннером «Нужен доступ к микрофону». Тесты - `capture_test.dart`
  («рекордер получает абсолютный путь»), `capture_start_outcome_test.dart`.
- **Жесты**: только зажатие 300 мс (тап - текстовый лист; тап-режим -
  v1.1/RG2). Распознаватель в КНОПКЕ (`LongPressGestureRecognizer(300 ms)`
  в RawGestureDetector + Listener для move/up - pointer routing по
  hit-test'у на down, корневой оверлей событий не отбирает); удержание
  без смещения выигрывает arena свайпа вкладок, смещение до 300 мс -
  свайп. **Прозрачному жестовому слою нужен `behavior:
  HitTestBehavior.opaque` на нижнем `Listener`**: `SizedBox.expand` без
  ребёнка не даёт hit-target, deferToChild-цепочка
  (Listener/RawGestureDetector) целиком false - без opaque кнопка мертва
  (tap/hold ничего не делают; найдено widget-тестами, шаг 16). opaque
  ставится на Listener, не на GestureDetector - иначе Listener вне
  hit-path и move/up не доходят до bloc. Дуги: три сектора по 70° вокруг пальца (верх Важно, лево
  Ветка, право Вопрос), радиус от 48, «перезарядка» возвратом в круг.
  Отпускание = СОХРАНИТЬ, никогда не отмена. Оверлей - корневой
  (`MaterialApp.builder` над Navigator, `CaptureOverlay`); системный back
  во время записи = финализировать; скрим - `AbsorbPointer`; анимации
  ticker-driven (явные `pump()` в тестах, `pumpAndSettle` не завершится).
  Волна - от РЕАЛЬНОЙ амплитуды (`ValueNotifier` контроллера, не стейт
  bloc - обновления чаще событий UI). **Оверлей без Scaffold: все Text
  обязаны иметь предка-Material** (`Material(type:
  MaterialType.transparency)` на корне оверлея) - иначе диагностический
  стиль «огромный красный шрифт с жёлтым двойным подчёркиванием» (не
  «несобранный шрифт»! виден в ЛЮБОМ режиме сборки, регресс test8 Fold 7;
  в «Мастерской» текст нормальный - там Scaffold). Таймер - в фоновой
  пилюле (наезжал на шапку таймлайна под скримом). Якорь дуг КЛАМПИТСЯ в
  безопасную зону (`CaptureBloc.clampAnchor`, кнопка передаёт MediaQuery) -
  палец у нижнего края наезжал на бар, метки обрезались; зоны считаются от
  клампнутого якоря (геометрия = математика секторов). Под FakeAsync: `Stream.cancel()`
  от `Stream.empty()`/broadcast не возобновляется - в фейках
  `StreamController(onCancel: () async {})`, в контроллере отмена подписки
  амплитуды не awaited.
- **Каркас**: «Ядро» - слот `NavTabs.capture` в центре бара (кнопка-
  действие, `selectTab` её игнорирует - вкладкой не выбирается; маршрут
  `/capture` - контракт внешних точек входа, диплинк - follow-up),
  рельс - `NavigationRail.leading`. «Мастерская» - вкладка справа от
  центра (`/workshop`) с бейджем неразобранных (`WorkshopBloc`,
  app-scoped в `MaterialApp.builder` рядом с CaptureBloc). Лист текста -
  на корневом навигаторе, ВЫШЕ BlocProvider'ов builder'а - bloc
  передаётся аргументом, не читается из context листа.
- **Плеер** - `just_audio` (`thought_player.dart`); на Linux/Windows
  реализации нет - гвард `ThoughtPlayer.supported`, `audio_session` -
  только Android (R14/R6: владелец аудио-сессии один, на iOS - record).
- **Приватность/логи**: содержание мысли в логах ЗАПРЕЩЕНО (только id/
  длительность/причина). Читаемость по id любым аккаунтом - известное
  ограничение, RELEASE-GATE RG1 перед 1.0.0 (см. пункт (8) чек-листа
  «новый тип» выше).

### Приглашение в существующий домен (шаг 30)

- Два пути domainJoin. Знакомство — как раньше: pending domainJoin новому
  знакомому, его accept = голос + присоединение (обе стороны уже в
  `participantsIds`). Существующий домен — `InvitationService.inviteToDomain`:
  каноническая запись → индекс `invitations/by-domain/<did>/<iid>` (значение
  `{"originatorId": …}` — `readRawPrefix` отдаёт только объекты с ключом в
  `id`) → при кворуме копия в инбокс приглашаемого со статусом `approved`;
  его «Принять» = присоединение (`_joinApprovedDomain`).
- Порядок статусов нового пути: `pending` (предложение, видят участники) →
  `approved` (кворум «все согласны»: все участники, кроме автора, чей голос
  стоит при создании; закрывший кворум доставляет копию в инбокс — правила
  разрешают участнику создать копию только поверх `approved` канонической
  записи) → `accepted`/`declined` (решение приглашаемого); «против» участника
  и отзыв автора — `canceled`. НОВЫХ статусов нет; `declined` — только за
  приглашаемым.
- Форма записи: `title` = имя домена, `description` = имя пригласившего,
  `inviteeName` = имя приглашаемого (снимки); префиксы рендерит читающая
  сторона из ARB. Легаси-записи (title «Приглашение в домен X», description
  пуст) показываются как раньше — различение по `description`.
- Истина — каноническая запись `invitations/<id>`: копия инбокса могла
  устареть (голос «против», отзыв), перед присоединением её надо перечитать.
  Приглашение — НЕ модель синка: локальная копия автора обновляется только
  `refreshOutgoingInvitations` (перечитыванием), синком не доезжает.
- Домен, созданный вручную, не имеет участников: перед приглашением
  само-регистрация создателя в `participantsIds` (без этого нет кворума,
  секции «Участники» и экспонирования). Приглашать может любой участник —
  правила участие автора при создании записи НЕ проверяют, клиент обязан.
- Приглашаемый в `participantsIds` не вносится голосующими: он вносит себя
  сам одной пачкой `saveModels([domain', me])` при «Принять» (новый экземпляр
  через `copyWith`); accepted пишется вслед за пачкой, отказ синка чинит
  guard идемпотентности (accepted без домена в `domainsIds` → повтор).
  Дубль-приглашение на пару (домен, приглашаемый) не создаётся; повторная
  отправка после `declined`/`canceled` — только НОВАЯ запись (сброс старой в
  pending бессмыслен: приглашаемый вернёт свой статус). Невысланное
  приглашение (нет подтверждения записи) откатывается целиком — у raw-записей
  очереди нет.
- Выдачу при кворуме делает закрывший голосованием; автор — запасной путь
  (`refreshOutgoingInvitations` доставляет approved без копии в инбоксе).
  Устаревшие записи индекса участники отфильтровывают по статусу канонической
  копии.

### Правила доступа RTDB (доступ по путям)

- **Правила кодируют доступ и форму конверта, а не схему типов (шаг 22,
  30.12.2026).** Единственное имя типа в правилах - `'User'` - граница
  владения (модель пользователя пишет только владелец, прежний и новый
  type); сторож - `firebase_rules_test.dart` («правила не называют имён
  типов, кроме 'User'»). Форма конверта: `id == $mid`; `type` - непустая
  строка до 64 символов (наличие раньше не проверялось вовсе); класс
  контейнер/ребёнок - по `registryId`; обратные ссылки - только по четырём
  замороженным link-картам (`children`/`domainsIds`/`tasks`/`contactList`,
  правила не итерируют ключи). **Тип существующей модели неизменяем в ОДНОЙ
  записи** (.write узла `models/$mid`) - иначе чужую модель уводят ретайпом
  в тип, который устройства владельца пропускают («ретайп-в-скрытие»);
  исключение одно: владелец (`$mid@a.aa`) заменяет на своём uid сквот
  (чужую не-User модель, записанную на `models/<uid>` до регистрации)
  своей User-моделью. Оговорка (T6, матрица
  `recreate_deleted_model_other_type_known_limitation`): УДАЛЕНИЕ +
  пересоздание тем же id другим типом правила пропускают (`!data.exists()`
  + stale-бэклинк) - барьер мягкий, закрывается серверной частью. Правила
  выкатываются раньше клиента - когда меняется доступ или форма конверта;
  новый тип модели правил не касается вовсе. Что требует деплоя правил:
  новый класс доступа (кто пишет), новая link-карта, изменение конверта
  или протокола реестров, потолок маркера схемы. Что НЕ требует: новый тип
  модели, новое необязательное поле, новый `jsonListPaths` - это только
  клиент (но приватный ПО СМЫСЛУ тип = новый класс доступа - см. чек-лист
  нового типа). Известные ограничения (T2/T6, матрица): чужой пишет и
  удаляет не-User модели в любом кластере
  (`new_type_by_stranger_known_limitation`,
  `delete_foreign_child_model_known_limitation`), delete+recreate другим
  типом (`recreate_deleted_model_other_type_known_limitation`), сквот пути
  uid - `squatter_writes_uid_path_known_limitation`/
  `owner_replaces_squatted_model`.
- **Каталог хранилищ** (`Repository.homeStorageCatalog`, шаг 40): пикер «дома»
  предлагает только типы с контракт-тестами и проверенной моделью доступа
  (в v1 — RTDB; Appwrite/Supabase показываются недействующими до строгих
  правил PR 5 и проверки доступности из РФ, Firestore не предлагается).
  Транспорт без контракт-тестов и проверенной модели доступа в пикер не
  попадает — это барьер и для новых типов.
- Корневые `.read`/`.write` закрыты (до 31.12.2026 действовало временное
  открытое окно). Доступ выдают только правила на путях: `models/$mid` и
  `registries/$rid` — любой аккаунт приложения (`<userId>@a.aa`), структуру и
  связи проверяет `.validate`; модель пользователя (`type == 'User'`, включая
  удаление) пишет только владелец — проверяются и прежний, и новый тип
  (иначе чужую модель перезаписывают с другим `type`); `push_tokens/<uid>` и
  `notification_rules/<uid>` — владелец; `push_intents/<uuid>` — пишут
  авторизованные, чтение закрыто (читает релей через Admin SDK);
  `invitations/<id>` — автор, адресат и участники домена приглашения, по
  данным, которые уже в базе (авторизация по `newData` позволяла бы захватить
  приглашение, зная id); автор, домен и адресат существующего приглашения
  неизменны; голос — только свой ключ и только участник домена, в копии
  инбокса — те же правила голоса; `invitations/by-user/<uid>/<id>` — читает
  владелец, пишет владелец или автор приглашения. `.info/connected`
  правилами не регулируется и приходит анонимному клиенту (проверено на
  эмуляторе) — триггер офлайн-логина зависит от этого.
- Изменение модели доступа = `database/database.rules.json` + ожидания в
  `tool/check_rules_backward_compatibility.py` (сценарий с актёрами
  u1/u2/u4/u5/u3/bad/anon: `expect='deny'` — намеренное ужесточение,
  `expect='allow'` — явное разрешение; без `expect` — обратная
  совместимость: разрешённое старыми правилами не должно сломаться) + при
  необходимости `test/integration/rules_access_emulator_test.dart` (тот же
  смысл живым SDK). Джоба `firebase-rules-compat` гоняет сценарий в CI; мерж
  в `main` автоматически деплоит правила в прод (`deploy-rules`), откат —
  revert коммита мержа.
- Грабли правил: `.write` дочернего узла НЕ ограничивает, если `.write`
  родителя истинен — ограничения только через `.validate`; `newData` в правиле
  узла — итоговое состояние этого узла (на уровне `$uid` не видно полей
  `$iid`); при удалении `newData` пуст — тип брать из `data`; **`.validate` не
  проверяется при записи `null`** — стереть чужой голос приглашения может
  любой, у кого есть `.write` на нём (в т.ч. адресат — голос «против»);
  поэтому клиент пишет приглашения слиянием **без** `approvals`
  (`saveRaw(merge: true)`; `update()` заменяет вложенный map целиком - голоса
  в сливаемой записи стёрли бы чужие), а свой голос - дочерним путём; одна
  лишняя скобка — эмулятор отвергает файл правил
  целиком и молча fallback'ит на permissive (статический тест проверяет
  баланс скобок); REST эмулятора не читает `.info/*`.
- Приглашение в существующий домен (шаг 30): индекс
  `invitations/by-domain/$did/$iid` читают участники домена
  (`participantsIds`), пишет и удаляет только автор канонической записи;
  выдачу одобренного приглашения в инбокс адресата делает любой участник
  домена — третий дизъюнкт `.write` узла `by-user/$uid/$iid` (копия обязана
  повторять статус и домен канонической записи, уже стоящей в `approved`).
  Участие автора приглашения в домене при создании записи правилами не
  проверяется — проверяет клиент (ужесточение — кандидат на отдельный
  hardening).
- Отрицание «чужой пишет User-модель» доказывает правило владельца только
  полноценной пачкой (модель + продолжение её реестра): голая запись поля
  контейнера (User, Domain) отвергается `.validate` и у владельца (контейнер
  пишется только вместе с новой транзакцией реестра), поэтому «голая»
  проверка проходит из-за `.validate`, а не из-за правила. Так проверяются
  смена `type` чужой модели (`retype_other_user_model` в матрице, тест
  «cannot be taken over» в `rules_access_emulator_test.dart`).
- Грабли эмулятора: в REST `Authorization: Bearer <любой>` = владелец и
  обходит правила (токены актёров — только через `?auth=`); в single-project
  mode правила из `firebase.json` достаются `<project>-default-rtdb`, поэтому
  правила в эмулятор пушатся REST'ом (`/.settings/rules.json`); firebase-tools
  в CI пиннится (`FIREBASE_TOOLS_VERSION=15.40.0` в `.github/workflows/dart.yml`):
  16.x требует JDK 25 и Node 22+, пара локальной разработки — 15.34.2/15.40.0
  и JDK 21 (`JAVA_HOME=/opt/homebrew/opt/openjdk@21`; на JDK 25 эмулятор не
  проверялся, на 17 не стартует).
- Грабли харнесса: клиентские тесты не могут чистить базу записью в корень —
  `tool/run_emulator_tests.sh` чистит её через REST с токеном владельца и
  гоняет файлы по одному; тест, пишущий User-модель, обязан войти под её id
  (`signInAs`); два «устройства» в тесте — два Firebase-приложения с отдельной
  авторизацией (в одном приложении авторизация одна: последний вошедший), и
  перед действиями актёра `Repository.instance` указывает на его репозиторий
  (`Model.linkTo` сохраняет через синглтон). Trap скрипта гасит только свой
  эмулятор (PID) — `pkill -f` убивал бы эмуляторы других сеансов.
- Инлайн `MemoryLocalStorage` collaboration-сюта НЕ ведёт очередь истории
  (базу ребейза): tombstones удалённых ключей map-полей (`_buildMapDeletions`)
  по пустой базе не находятся — сервер не получает `parents/<old> = null`
  (диагностика шага 52: слияние переродительяло домен, а ссылка на прежнего
  владельца оставалась). Сценариям с tombstones нужен стаб с очередью —
  `test/testing/memory_local_storage.dart` (putIfAbsent-база, неразрушающее
  чтение, `clearHistoryQueueHead` = снимок modelsMap) или подкласс с ней
  (`MergeLocalStorage` в collaboration_emulator_test.dart).
- Порты и namespace эмуляторов — `tool/emulator_env.sh` (его source'ят все
  харнесс-скрипты): умолчания closers-test/9099/9000/4400/5001, переопределяются
  `EMULATOR_PROJECT`/`EMULATOR_AUTH_PORT`/`EMULATOR_DB_PORT`/`EMULATOR_HUB_PORT`/
  `EMULATOR_FUNCTIONS_PORT`/`EMULATOR_LOGGING_PORT` (порт logging-эмулятора CLI,
  4500 — без него два одновременных CLI крашатся на bind 4500)/`EMULATOR_HOST`
  (хост из тестов)/`EMULATOR_REST_HOST`
  (хост для curl); `EMULATOR_PORT_OFFSET=N` сдвигает все порты для параллельных
  сеансов. Скрипты ждут СВОЙ эмулятор (`wait_for_own_emulator`): процесс умер или
  таймаут — выход 1 без правил, чистки базы и тестов (иначе при занятых портах
  харнесс «успешно» подхватывал чужой эмулятор, заливал в него правила и стирал
  его базу). Перед стартом своего firebase порты проверяются на занятость
  (`assert_emulator_ports_free`): чужой эмулятор на наших портах — падение сразу
  с подсказкой про `EMULATOR_PORT_OFFSET`, а не «подхватывание». Каталог харнесса
  `EMULATOR_DIR` при offset получает суффикс (`firebase_emulator-20`), иначе
  параллельные сеансы переписывали firebase.json друг друга. Web-раннеры
  (`run_emulator_tests.sh`/`run_firebase_emulator_tests.sh`) не верят rc=0:
  без маркера «…tests passed» (VM: «All tests passed!», chrome: «🎉 N tests
  passed.») сьют считается непрогнанным (гонка общей
  `build/native_assets` параллельных flutter test «глотает» сьют молча).
  Тесты читают
  проект/порты/хост из dart-define `EMULATOR_*` с теми же
  умолчаниями (старый `E2E_EMULATOR_HOST` → `EMULATOR_HOST`).
- REST-GET к RTDB-эмулятору из chrome-тестов (`dart:html` `HttpRequest`,
  образец — `test/integration/schema_lock_emulator_test.dart`) кешируется
  браузером: эмулятор не отдаёт cache-заголовков, и повторный GET того же
  узла после записи возвращает СТАРЫЙ ответ (assert видел «null» при
  живых данных). Cache-buster (уникальный `_b=N`, счётчик страницы)
  обязателен на каждом GET.
- Несинхронённые правки «перезапущенного» устройства (эмуляция апдейта
  приложения в тестах) живут в очереди ИСТОРИИ локального хранилища,
  а не в `outgoingChanges` (он пуст после рестарта): до remote их
  доставляет сверка реестров — транспорт готов → reconcile сравнивает
  головы → requeue кластера → запись. Поллить появление модели в remote
  (REST GET с buster'ом), не опустошение `outgoingChanges`; условие
  `isNotEmpty` на нём выходит из цикла мгновенно и маскирует отсутствие
  записи.
- Подписка реестров после отказа мертва: `onError`/`onDone` снимают её и
  сбрасывают список отслеживаемых реестров ЭТОГО хранилища
  (`_watchedIdsByStorage` — карта «хранилище → множество id»; живые подписки
  прочих хранилищ не пересоздаются), следующий `updateRegistryWatches()`
  (после авторизации или реконнекта) переустанавливает (тест - `Registry
  watch recovery` в `test/repository_test.dart`). В CI джоба
  `firebase-rules-compat` гоняет и матрицу, и эмуляторные сьюты живым SDK.
- Подписки реестров resolve'ят реестр контейнера теми же двумя источниками,
  что и синк: поле модели, при пустом поле — строки реестра по parentId
  (`_watchRegistryIdOf`).
  Экземпляры контейнера без registryId — штатная ситуация (UI/linkTo/
  экспонирование пишут копии; синк ставит id только на ОТПРАВЛЯЕМЫЙ
  экземпляр пачки). Field-only выборка молча выкидывала домен из подписок
  на каждом пересоборе (логин/reconnect): чужие транзакции домена не
  доставлялись, пока сами пользователи снова не записали в домен — тогда
  начальное onValue-событие привозило весь бэклог одним куском (прод, шаг
  37: список задач не доезжал до партнёра до создания в нём задачи; тест —
  «TaskList created by A in the shared domain reaches B without any task»
  в `collaboration_emulator_test.dart`). In-memory-стабы тестов обязаны
  зеркалить семантику IsarStorage.getRegistry(parentId:) — строки прежде
  поля (см. `test/testing/memory_local_storage.dart`; field-based стаб
  collaboration-сюта давал вилку реестра: пачка уходила в новый реестр,
  который никто не смотрит).
- `FirebaseStorage.connection` — поток состояния: подписчик сразу получает
  текущее значение (broadcast терял первое, пришедшее до подписки).
- Готовность транспорта — по-хранилищно: один неготовый транспорт (нет сети
  или аккаунта) не останавливает ни входящее чтение, ни подписки реестров
  исправных хранилищ. Чтение (`_getFromAllRemoteStorages`) возвращает
  `RemoteRead {items, answered, failed}`: объект помечается
  синхронизированным (`syncedThisTime`), только когда его маршрутизированное
  хранилище ответило (готово и прочитано без исключения; отсутствие объекта —
  тоже ответ); объекты неготовых хранилищ остаются запрошенными
  (в `incomingSyncIds`) и дочитываются ближайшим циклом после готовности —
  событие соединения (`_onRemoteConnected`: доавторизация →
  `updateRegistryWatches` → `postponeSync`) гарантирует этот цикл. Отказ
  чтения готового хранилища не роняет чтение других и перепланирует цикл
  (`postponeSync(30)`). Подписки реестров ставятся по каждому готовому
  хранилищу со своим набором id; неготовое подписывается на ближайшем
  `updateRegistryWatches` после готовности. Общий затвор `_storagesReady`
  остался только предохранителем сверки реестров (ей нужно отличать
  «реестра нет» от «читать не удалось»). Было: один неготовый транспорт
  глушил входящее чтение целиком и отменял подписки во всех хранилищах.
  Тесты — группы `Per-storage readiness` в `test/repository_test.dart`.
- Анонимные чтения: доступ к моделям и реестрам для анонимов закрыт, поэтому
  синк не читает неготовый транспорт (`RemoteStorage.isReady` — нет сети или
  аккаунта, например после выхода) и не помечает такие объекты
  синхронизированными (готовность по-хранилищно — см. пункт выше; после
  выхода готовых хранилищ нет, чтение ничего не помечает); подписки реестров
  ставятся только под готовым аккаунтом
  (`authRemoteStorages` и `_onRemoteConnected` вызывают
  `updateRegistryWatches` заново), ошибки подписки пробрасываются в поток с
  `onError`; `getItems` не подписывается на модели. Иначе каждый цикл после
  выхода превращался в необработанную ошибку (регресс auth-e2e, 8/10).
- Что осталось открытым: чтение чужих User-моделей разрешено всем
  авторизованным (клиент читает их для имён и аватаров в нескольких местах) —
  ужесточение вместе с проекциями; стирание чужих голосов и строгий кворум
  приглашений — за серверной частью (Cloud Function: `.validate` не видит
  `null`); матрица доступа в `check_rules_backward_compatibility.py`
  фиксирует стирание голоса как «allow» (`vote_erasure_known_limitation`),
  чтобы его закрытие не прошло незамеченным.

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
- **Сессия транспорта персистентна — личность сверяется.** Firebase Auth
  переживает выход и перезапуск процесса: после logout офлайн-логин нового
  пользователя наследовал сессию прежнего — `isAuthenticated` истинен,
  повторная авторизация при возврате сети пропускалась, поздняя регистрация
  офлайн-учётки не шла, синк писал User-модель не-владельцем, правила
  отвергали батч с разрушительным откатом (prod: POCO/P20/A15/AYYA, сценарий
  C офлайн→онлайн, 17.12.2026; «лечилось» только перезапуском — его
  стартовый `authRemoteStorages` не имеет isAuthenticated-скипа). Фикс:
  `RemoteStorage.authLogin` — личность, доказанная в этом процессе;
  `isReady`/`_ensureWritable`/`_write`/`_writeConfirmed` требуют её (иначе
  `not-authenticated`, откатов нет), `_authenticatePendingStorages`
  переавторизует сессию чужой личности, `myId = null` (выход) делает
  `signOut` всех хранилищ и забывает watch-подписки с картой маршрутизации
  реестров `_registryStorageKeys` — иначе watch-список дозаполняется
  реестрами прежнего пользователя.
- **Контракт транспорта: запись подтверждена сервером или брошено исключение.**
  `RemoteStorage.saveItems`/`deleteItems` возвращают число только после
  ответа сервера; нет сети / аккаунта / инициализации, сетевая или неизвестная
  ошибка → `RemoteStorageUnavailable` (репозиторий оставляет пачку и голову
  истории в очереди, `Sync deferred (<code>)` в логе); `permission-denied` у
  авторизованного → `RemoteStorageWriteCollision` (откат правок, как раньше).
  `saveRaw`/`saveRawChild` (push_tokens, приглашения) без авторизованного
  пользователя не пишут и возвращают `false` (у raw-записей нет очереди с
  повтором); офлайн с аккаунтом — как раньше, очередь SDK. Контракт
  реализован в `FirebaseStorage` и `AppwriteStorage`; `CloudFirestoreStorage`/`SupabaseStorage` —
  todo.
  Completion SDK — не подтверждение: без сети `database.update()` висит, а
  после включения сети SDK выталкивает отложенную запись без авторизации —
  правила отвечают permission-denied (диагностика 15.12, POCO и A15: шторм
  `saveItems error (permission-denied)`); для путей без слушателя колбэк
  вызывается локально. Поэтому `FirebaseStorage` пишет только при
  `.info/connected` и `currentUser != null` (`isReady`). Слушателей на
  `models/` транспорт не держит: `getItems` читает только `get()` —
  отладочная `onChildChanged`-подписка текла (не отменялась, на каждый вызов)
  и ломала посылку «путь без слушателя». Контракт реализован во всех
  транспортах: `FirebaseStorage`, `AppwriteStorage` (#117), а также
  `SupabaseStorage` (коллизия головы реестра — атомарный условный UPDATE
  с `.lt`) и `CloudFirestoreStorage` (коллизия — runTransaction; внешний
  таймаут обязателен: офлайн SDK ставит запись в локальный кеш и не
  завершает Future до возврата сети).
- **init(false) из-за отсутствующей конфигурации сборки не валит логин.**
  Транспорт помечает ветку «нет dart-define/ключа» флагом
  `RemoteStorage.initUnconfigured`; `tryLogin`/`initRemoteStorages`
  выбрасывают такое хранилище из сессии (skip, как disabled/unknown type),
  настоящий отказ (битый instance из настроек) и сетевые ошибки —
  `success = false` как раньше. Appwrite/Supabase помечают ветку
  отсутствующего ключа; сброс флага — ПЕРВОЙ строкой init на КАЖДОМ пути,
  иначе повторный init уносит протухшую пометку и битые настройки
  маскируются под «нет конфигурации» (юнит-тесты re-use сценария в
  `appwrite_storage_test`/`supabase_init_unconfigured_test`). Новый транспорт
  обязан делать так же (прод-баг #117: дефолтные настройки включают Appwrite,
  CI-сборки без APPWRITE_PROJECT_ID валили вход существующего пользователя).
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
  синк удалил бы модель и тут же перезаписал. Код `offline` больше не ждёт
  только событие соединения: `.info/connected` на OEM-прошивках может молчать
  6-10+ минут при рабочей сети (ферма 18.12, P20/P20-класс) — офлайн-цикл
  ретраится сам с бэкоффом 5→10→20→40→60 с (кап; сброс счётчика в циклах,
  подтверждённых сервером — рядом с `_setSyncBlocked(null)`), перед
  офлайн-ретраем ВСЕ транспорты кикаются `goOnline()` (без гейта
  `!isConnected`: свежий инстанс до первого ответа `.info/connected` имеет
  `isConnected == true` — после relogin его кик пропускался и соединение
  за idle не оживало вовсе; run 51419153108)
  (`RemoteStorage.goOnline` — кик соединения, no-op по умолчанию; в
  FirebaseStorage под `!_ready` молчит, а goOnline SDK снимает только
  repo_interrupt — соединение, закрытое SDK за простой (connection_idle),
  будит одноразовый ЛИСТЕН на `models/__connection_probe__` в том же
  goOnline; get() не годится — `.info/connected` отвечает локально, операции
  к сокету не порождает, resume не происходит). Будят очередь и
  системные сигналы:
  `connectivity_plus` (любое изменение сети, `systemConnectivityChanges` в
  `lib/repository/repository/system_connectivity.dart`) и
  `AppLifecycleListener.onResume` в `app.dart` → `Repository.wakeRemoteStorages()`
  (кик + сверка + postponeSync). Реальный connectivity-источник подписывается
  лениво в `init()` в guarded-зоне: в VM-тестах без мок-канала
  MissingPluginException уходит в print и никого не роняет (инъекция
  `systemWake` в конструкторе — для тестов). 65s idle-relogin e2e в общем
  CI-сьйте выключен (гейт `E2E_IDLE_RELOGIN=1` → dart-define, ферма/руками):
  на CI-эмуляторе android транспорт после idle не оживает даже
  listen-пробой — среда эмулятора (локальная ферма проходит), падение
  каскадило хвост сьюта (reports/42-e2e-relogin-cascade.md).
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
- **Изоляция частичной отправки (шаг 57, follow-up ревью #199).** Окно
  истории — трёхслотовое по модели: `cur` (historyIdx 0, видит UI), `base`
  (H, база ребейза), `pend` (H+1, состояние окна). `clearHistoryQueueHead()`
  продвигает окно ВСЕХ моделей разом — при замке схемы отправляемые кластеры
  уходят частичным окном: `syncWithRemoteStorage(..., partial: true)` закрывает
  окно вызовом `confirmHistoryQueueHead(ids пачки)` (pend → base, только
  перечисленные модели; модель без cur — строки снимаются целиком), и база
  ребейза удержанных правок остаётся свежей (без этого повторная правка
  отправленной при живом замке давала ложный конфликт ребейза и потерянные
  tombstones). Откат в denied/merge-ветках восстанавливает только `oldItems ∩
  пачка` (универсально, и в полном окне — попутно чинит откат входящих с
  remote моделей того же окна), голова в частичном окне не чистится.
  Подтверждённые удаления снимают свои строки окна сразу (`confirm` после
  `deleteItem`). Guard кросс-ссылок (`_blockedByLockedRef`): `me` с
  `domainsIds` на залоченный непросинканный домен (пустой `registryId`) без
  записи в `domainStorages` удерживается ЦЕЛИКОМ — правила RTDB отвергли бы
  его запись без домена в той же пачке. Hold целиком остался fallback'ом:
  `home-unavailable` (шаг 57 follow-up Q4: маршрутируемые уходят частичным
  окном `partialHome`, кластер «дома» ждёт; hold целиком — только когда
  маршрутируемых отправляемых нет), `sendable = ∅`, guard. Пара
  «storeItems состояния окна → перестановка базы» синхронна, без await между
  (I5). Инварианты очереди I1–I11 и сценарии S1–S13 — дизайн 57
  (`reports/57-partial-send-isolation-design.md`); зеркала обязаны в
  `test/testing/memory_local_storage.dart` и `MergeLocalStorage` (R2: no-op
  по умолчанию маскирует отсутствие зеркала), тесты — группы «partial window»
  на Isar (A), стабе (B) и `storage_schema_test.dart` (C).
- **Стабилизация слоя синка (шаг 56).** Цикл разнесён на фазы
  `_syncDeletionsPhase/_syncWritePhase/_syncIncomingPhase`; таблица решений
  окна — чистый `planSyncWindow`
  (`lib/repository/repository/sync_window.dart`,
  `SyncWindowPlan{kind: full|partial|partialHome|holdHome|holdReference|holdLocked}`),
  тестируется без Repository (`test/sync_window_test.dart`); закрытие окна —
  один `_closeHistoryWindow({partial, ids})` (комментарий I5/R6 в одном
  месте). Guard `_blockedByLockedRef` (дыры из ревью 5.4 #215, п. 2):
  карта — из ОТПРАВЛЯЕМОГО экземпляра (`model.domainStorages`, не кэш
  `me`); guard смотрит только ПОБЕДИТЕЛЯ пачки (последний экземпляр id —
  устаревший дубль не удерживает окно, которое правила пропустили бы —
  C9/C14); легаси-ссылки `children` наравне с `domainsIds`; домен не найден
  локально — hold при замке в очереди (в разблокированном полном окне —
  пропуск: «домен ещё доезжает»); маршрут домена проверяется независимо от
  очереди (R8 — после перезапуска под замком несинкнутый домен в очереди
  отсутствует, очередь в памяти). Success-path: id пачки вне `localUpdates`
  (local-only в раунде ребейза) дописываются ОТПРАВЛЕННЫМ состоянием
  (I5/R6 — иначе pend такой модели, перезаписанный поздней правкой во время
  сетевого await, уехал бы в базу ребейза как подтверждённый). Фаззинг —
  `test/sync_fuzz_test.dart`: «N частичных окон подряд» (байт-в-байт
  удержанные, продвижение базы отправленных — слабость A7), F1/F2 (находки
  ревью: входящие с remote не откатываются; удалённая не воскресает по
  мёртвой строке), mesh-конверты с базой (правило 4, эхо, дедуп по ref);
  случайный генератор (фиксированные seed, эталонная книга на Isar+зеркале)
  — база follow-up: пересечение «рестарт под замком -> удержанные
  pend-строки -> deny/ребейз» требует трассировки syncedThisTime и
  registryId-штампов.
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
- **Грабли типизированных выборок хранилища**: `getItems<T>` на Isar строит
  значение фабрикой по `json['type']` без проверки типа (каст — на
  реифицированном `Map<String, T>`), а `MemoryLocalStorage` фильтрует по
  `is T` — бага на стабе НЕВИДИМА. Чтение по id с заранее неизвестным
  типом (легаси-ссылки `me.children`: там и ContactList знакомства,
  `me.linkTo(list)` идёт через базовый `Model.linkTo`) — только
  `getItems<Model>` + `is`-проверка: `getItems<Domain>` по не-доменному id
  бросал TypeError и ронял ВЕСЬ цикл синка (регресс main 01.01.2027,
  PR #228: очередь знакомства не подтверждалась никогда,
  `syncBlockedCode=null`, patrol «8/9 changes left»; фаза без ContactList
  оставалась зелёной и маскировала). Зеркало стаба обязано повторять
  слепой каст Isar (см. `test/sync_guard_children_types_test.dart`).
- `createUserRemoteStorages` всегда ставит модель пользователя в очередь
  (`saveModel(me)`) и не рвётся на сетевой ошибке регистрации;
  `PushNotificationService.initOnLogin` вызывается из `_finishLoginSetup`
  экрана логина во всех трёх ветках (модель и `push_tokens/<uid>` появляются
  в remote без перезапуска).
- Имя контакта и заголовок приглашения берутся из `me.name` отправителя:
  пустое имя → «Знакомство с » и контакт с пустым именем.
- Голова реестра на транспорте - скаляр `registries/$rid/lastIdx`; выводить её из
  ключей limit-выборки `transactions` нельзя: узел хранится RTDB-массивом
  (последовательные целые ключи), ограниченная выборка приходит позиционно, и ключ
  ребёнка не равен индексу транзакции (прод 17.12.2026, POCO: `limitToLast(1)` вернул
  ключ "0" при серверной голове 2 → ложный «ahead» сверки → деструктивный сброс
  подтверждённых строк → батч отвергнут append-only правилом `lastIdx.validate` →
  откат правок). `readRegistry` читает транзакции адресно (путь по индексу).
  `getRegistry(id:)` фильтрует по id реестра - этим оживают fork-защита
  `_knownRegistryOf`, дедуп локальной головы в `onRemoteRegistryChange` и
  маршрутизация `_storageForRegistry`; `replaceRegistry` не принимает замену
  чужого контейнера; сверка проверяет принадлежность удалённого реестра
  (`metadata.parentId`/`id`) и при расхождении или неконклюзивном чтении
  (lastIdx есть, транзакции не прочитались) пропускает контейнер, не сбрасывая
  строки; неготовность транспорта пробрасывается (отмена сверки), прочая
  ошибка по одному реестру - skip контейнера, не подменяя «реестра нет».
  Подписки Firebase-транспора
  регистрируются в `runZonedGuarded`: `convertPlatformException` FlutterFire бросает
  внутри трансформера broadcast-потока мимо `onError` (unhandled exception в зоне).
  Пустые id (list-поля с дефолтом '') не доходят до транспорта: `getItem('')`
  читал бы узел `/models` целиком (`.read` правилами закрыт - permission-denied на
  каждый цикл). `_requeueCluster` обходит и `TaskList.tasks` - задачи не являются
  children списка и без этого выпадали из кластера после сброса реестра.
- **Tombstones считаются и по list-полям** (`participantsIds`, `participantIds`…): на
  сервере RTDB списки лежат теми же словарями `{значение: ''}`, что и map-поля, и без
  tombstone ушедший элемент оставался на сервере и возвращался при чтении (после
  слияния учёток — участник-фантом прежнего id в домене; после смены исполнителя —
  прежний в участниках задачи). `_buildMapDeletions` берёт перечень list-путей из
  объявления моделей (`ModelFactory.jsonListPaths` через `FirebaseStorage().models[type]`);
  пустые id tombstone'ом не идут (пустой ключ снёс бы поле), вложенные пути (`a.b`) не
  разбираются. Тесты — `test/list_field_tombstones_test.dart`, эмуляторный сценарий
  слияния в `collaboration_emulator_test.dart`.
- **Домашнее хранилище (шаг 40)** = `me.storageKey` — явный и непустой у каждого
  нового пользователя (`Repository.applyHomeStorage` на экранах входа: новый
  пользователь подключает ТОЛЬКО «дом», `User.defaultSettings()` — только RTDB
  `closers-cd24f`). Один резолвер вместо фолбэков «первое подключённое»:
  `Repository.homeStorage()` (явный ключ — только его хранилище, не подключено —
  `null`, БЕЗ переброса; пустой ключ — легаси, первое подключённое как раньше) и
  `homeStorageKeyOrEmpty()` (адрес «дома» для QR знакомства и нового домена).
  При явном «доме», который не подключён (выключен в настройках, выброшен из
  сессии как неконфигурированный в сборке), записи, удаления и чтения кластера
  пропускаются с print, очередь и история остаются на месте; правки и удаления
  не вычищаются из очереди (окно записи — частичное: маршрутируемые в другие
  хранилища модели уходят, кластер «дома» удержан до подключения, шаг 57
  follow-up Q4), синк откладывается с кодом `home-unavailable` (баннер), снимается
  подтверждённым сервером циклом. Легаси с пустым `storageKey` не меняется — в
  модель ничего не дописывается, всё едет в первое подключённое, как раньше.
  Перенос данных на другое хранилище (миграция «дома») — отдельный дизайн, в v1
  запрещён. Тесты — `test/storage_home_test.dart`.
- **`attemptLogin(userId, secret, {required homeStorageKey})`** — вход с
  классификацией исхода (`LoginOutcome`: успех / неверный ID или секрет /
  хранилище недоступно / не настроено в сборке); экран входа показывает
  сообщение по каждому исходу — молчаливых путей нет. `tryLogin` — обёртка
  над общим ядром `_runLogin`, возвращает `bool` (харнесс e2e и старые тесты
  не менялись).

### Экспонирование (приватность: одна модель — один кластер — одна политика доступа)

- Оригиналы (`User`-модель, статусы, личные задачи и события) приватны; в общий домен
  идут только маскированные копии. Их создаёт, обновляет и удаляет
  `Repository.exposition` (`lib/repository/repository/exposition.dart`) из хуков
  `saveModel`/`saveModels`/`deleteModel`. Копии пишутся ТОЛЬКО для своих оригиналов;
  чужие приходят синком и не трогаются.
- **Чужую `User`-модель не читать.** Нужен другой участник — брать карточку
  `Exposition.profileCard(repo, domainId, userId)`: своя модель целиком, чужая — id + имя
  из `MemberProfile`, `null`, пока профиль не приехал. Симптом чтения: пустые имена в
  пикере исполнителя и на нитях группы.
- Id копии детерминированный (`Exposition.copyId` и обёртки `profileId`/`stateCopyId`/
  `busyCopyId`): один оригинал в одном домене = одна модель. Случайные id копиям не
  давать — повторное экспонирование обязано обновлять копию, а не плодить новую.
- Копия «Занят» (`Schedulable.isExpositionCopy`) — не событие: `PushIntentPublisher` и
  локальные уведомления (`event_interpreter.dart`) её пропускают. Новый обработчик
  `Task`/`TimelineEvent` (интерпретатор пушей, уведомления) обязан делать так же.
- Резолвер таймлайна (`graph_resolver.dart`): свою копию пропускает всегда, чужую
  «Занят» собирает только для группового вида (`othersCopies`); владелец чужой копии —
  `participantIds.first`, а не фокусный пользователь (иначе чужая занятость встаёт и на
  мою нить).
- В групповом виде копия «Занят» показывается ТОЛЬКО маской («Занят • <метка>» /
  «Занят • Личное время»): `slotVisibilityFor` (`lib/timeline/schedule_engine.dart`)
  проверяет `isExpositionCopy` ДО проверки кластера. Копия прилинкована к домену, и без
  этой проверки она рендерилась бы полной карточкой с пустым названием.
- Видимость в групповом виде = кластер ноды: полный показ, если домен страницы — предок
  ЛЮБОЙ глубины (`SchedulableRef.domainIds`), а не только прямой родитель. Задача домена
  лежит `Domain → TaskList → Task`; одноступенчатая проверка `parents` прятала её под
  «Занят • Личное время» (23.12.2026). Нода домена с хозяевами (`SchedulableRef.owners`:
  исполнитель, если назван, иначе участники; признак `isAssigned`) стоит только на нитях
  хозяев и не попадает в личный день остальных; без хозяев она общая — нить зрителя и
  личный день у всех. **Каноническая семантика (пользователь, 26–27.12.2026):** личный
  таймлайн — только свои задачи; таймлайн домена — ВСЕ задачи домена видны всем
  участникам всегда, полными карточками и без выделения нити (карточки всех нитей
  делят правую панель — одна цепочка упаковки, `cardChainOf`; `_groupCards` не
  фильтрует по выделенной нити); маскировка — только у экспонированных копий и
  чужих доменов. Исполнитель важнее списка участников: участников задачи ведёт
  `Task.withExecutor` (новый входит, прежний уходит), старые записи с прежними
  исполнителями в списке показом не наказываются (прод 24.12.2026: задача с одним
  исполнителем стояла «парной» в двух колонках).
- Три состояния дела на таймлайне: исполнитель назван — его нить; исполнителя нет, а
  время стоит — «нужен исполнитель» (`SchedulableRef.needsExecutor`): янтарь
  статусной палитры, ореол вокруг пилюли, значок поручения, стоит на нитях участников
  или зрителя; ни исполнителя, ни времени — необработанная, в `schedulables` не
  попадает (резолвер пропускает ноды без времени при любом окне; для «Вставить в окно»
  их отдаёт `collectBacklog`). Копии экспонирования и события «+» (им исполнитель не
  свойственен — `Schedulable.isAssignable`) под «нужен исполнитель» не попадают.
- Детали и гочи группового вида — `docs/ai/10-timeline.md`.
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
- Статус расшарен в домены из `ContextStateNode.sharedDomainIds` (list-поле → объявлено
  в `ContextStateNode.jsonListPaths`); профиль и «Занят» — во все общие домены, где я
  участник.
- Новый тип модели в `Domain.children` = запись в манифесте
  `kAllowedParentTypes` (шаг 22: правила типов не проверяют, матрица и
  деплой не нужны; для `MemberProfile` сделано по старому порядку).
- Тестовый сид (`test/testing/demo_graph.dart`) строит граф теми же копиями
  (`shareState`, `busyCopy`, `exposeProfiles`); чужие `User`-модели и нерасшарённые
  статусы в `Domain.children` не класть.
- Ошибка экспонирования пишется в лог строками `Exposition: ...` (сбрасывает отпечаток
  сверки, чтобы следующая прошла по всем делам) и не роняет
  сохранение оригинала. «Копия не появилась» — смотреть `exposition.dart`; unit-тесты
  механизма — `test/exposition_test.dart`.

### Эволюция схемы данных (принцип, 16.12.2026)

Подробно - `docs/ai/01-architecture.md`, «Эволюция схемы данных».

- **Модели в Isar - единственная точка истины.** Удалённое хранилище - только способ
  передачи между устройствами (в перспективе - p2p без удалённых хранилищ). Локальные
  данные нельзя терять никогда; сброс локальной базы с «пересинхронизацией» не
  допускается - пересинхронизировать не из чего. Данные пользователя нужно уметь
  передавать между его устройствами для сохранности. На web локальные данные пропадают:
  накопленное бережно сохраняют и передают в Isar на телефоне (временная мера -
  удалённое хранилище).
- **Между версиями приложения данные совместимы или мигрированы на устройстве.**
  Миграции выполняет само устройство над своими данными; транспорт и сервер данные
  никогда не переписывают.
- **Раннер миграций** — `runDataMigrations` (`lib/local_storage/migrations.dart`),
  вызывается в `Repository.init()` сразу после открытия локального хранилища, до
  `instance`, сети и таймера синка; никогда не бросает. Список — `kDataMigrations`
  (версии строго с 1 без дыр, `kCurrentDataVersion` — последняя); журнал применённых
  версий — строка `schema.data_migrations` в OperationalBox (JSON
  `{"v": 1, "current": N, "applied": {...}}`), читается и пишется штатными
  `getOperational`/`setOperational` — схема Isar и интерфейс `LocalStorage` не
  меняются. «Нет журнала — нет миграций»: если запись журнала не читается обратно
  (хранилище не открылось), миграции не выполняются. Одна реальная миграция = один
  элемент `kDataMigrations` с номером `последняя + 1` и правкой `kCurrentDataVersion`;
  упавшая миграция останавливает прогон на своей версии (старт приложения
  продолжается). Контракт миграции: меняются только локальные данные (настройки,
  секреты, оперативные ключи, op-items); документы синхронизируемых моделей не
  переписываются, пока не все писатели хранилища на новой форме; производные данные
  (копии экспонирования) не мигрируют никогда — их пересобирает сверка.
- **Первичные данные меняются только аддитивно.** JSON - протокол: новое поле
  необязательно и имеет умолчание, новый тип старый клиент пропускает (фабрика моделей
  возвращает null), правила RTDB выкатываются раньше клиента - когда меняется доступ
  или форма конверта; новый тип модели правил не касается вовсе (шаг 22). Пропущенное
  старым клиентом не теряется навсегда: при смене версии приложения (`kAppVersion`,
  persisted ключ `schema.refetch_last_app_version` в OperationalBox) одноразовый проход
  (`Repository._refetchSkippedModels`, D11) ставит в очередь синка id из changes
  локальных реестров отслеживаемых контейнеров, которых нет локально, и ближайший
  цикл дочитывает их уже новой фабрикой; отбор именно по отсутствию (не сброс всех
  помеченных - это был бы пересинхрон). Переименование, удаление
  и смена смысла поля - ломающее изменение: нужна миграция на устройстве.
- **Замок схемы хранилища (шаг 10)** — маркер `schema/version` в корне КАЖДОГО
  хранилища (классификация и константы - `lib/repository/repository/storage_schema.dart`,
  `kStorageProtocolVersion`). Это версия КОНТРАКТА хранилища (пути, конверт записи,
  протокол реестров) - не формы документов (её ведёт `kCurrentDataVersion`) и не
  контейнера Isar. Поднимается только при ломающем изменении контракта; аддитивные
  изменения версию не меняют. Клиент читает маркер до первой записи и подписок
  (в начале цикла синка, таймаут - на стороне репозитория; перечитывание - по событию:
  соединение, wake, отказ прав; не-RTDB транспорта в v1 за маркером не ходят -
  «без замка»). «Слишком новое» (маркер > сборки) - пауза целиком: чтение, запись
  и подписки пропускаются как у неготового хранилища; залоченные кластеры не
  пишутся, отправляемые уходят ЧАСТИЧНЫМ окном (шаг 57 - изоляция частичной
  отправки: `confirmHistoryQueueHead` закрывает окно истории только для
  отправленной пачки, база ребейза удержанных остаётся свежей; hold целиком
  остался fallback'ом для guard'а кросс-ссылок и sendable = ∅), удаления и
  не-модели фильтруются по-хранилищно; баннер
  `schema-too-new`. Без маркера = легаси: совместимо, маркер поднимается лениво
  (saveRaw, один раз за сессию, отказ - не повторять до реконнекта; чужие правила
  без узла schema - «без замка», не ошибка). Чего замок НЕ делает: не останавливает
  сборки, о маркере не знающие. Правила узла (деплой раньше клиента): пишет любой
  аккаунт приложения, но целым числом ≥ 1, не ниже стоящей, БЕЗ удаления
  (`.validate` при null не проверяется) и НЕ ВЫШЕ ПОТОЛКА в `.write` (=
  `kStorageProtocolVersion` на момент деплоя; статический инвариант в
  firebase_rules_test сверяет потолок с клиентом) - иначе любой аккаунт ставил бы
  всем знающим о маркере клиентам персистентную паузу (DoS-ревью #199).
  ПОДЪЁМ ВЕРСИИ - ДЕПЛОЙ-АКТ: правила с новым потолком → ферма → релиз
  (docs/ai/05-build.md, «Подъём версии контракта хранилища»); сброс застрявшего
  маркера - только консоль/Admin SDK (владелец хранилища); серверная проверка
  версии - за Cloud Function, вне v1. Не-RTDB транспорта реализуют тот же
  контракт «документ schema в корне» в своих шагах. Follow-up: приглашения
  (invitations.dart) пока пишут мимо предиката замка - закрыть за F1 (#198);
  подписка на узел schema (второй клиент узнаёт о подъёме сразу) - отдельный шаг.
- **Схему коробок Isar не менять без нужды** (у Isar нет миграций: старая база не
  открывается новой схемой). Данные моделей - JSON-документы в универсальных коробках,
  их эволюция схему Isar не трогает. Если схема коробок всё же меняется - только
  аддитивно, с проверкой открытия базы предыдущей версии; на web (IndexedDB) Isar схему
  не переносит - документы переносят до пересоздания базы, ничего не теряя.
- **Производные данные не мигрируют - пересобирают.** Копии экспонирования, индексы и
  кэши выводятся из оригиналов: расхождение чинит идемпотентная сверка
  (`Exposition.reconcile()`). Отсутствие оригинала на устройстве - не удаление: копию
  убирают только явное удаление, отзыв или истёкший срок действия.
- **До первых настоящих пользователей - единственное исключение:** тестовые устройства
  при ломающих изменениях очищаются вручную. Очистка прода без очистки локальных данных
  бессмысленна: устройство со старыми данными зальёт старый мир обратно.
- **Чужое хранилище со своими правилами клиент обновить не может** - клиент видит его
  версию и не пишет в несовместимое, но локальная работа и локальные данные от этого
  не страдают.
- Любое изменение моделей, правил или транспортов - со сценарием совместимости в
  `tool/check_rules_backward_compatibility.py` (старая форма записи проходит новые
  правила и наоборот).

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

### Mesh (p2p, шаг 51): посадка в repository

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

### Холодная копия (RFC #211, этап 1 PRIVATE_OWN: только backup, без offload)

Дизайн — `~/.opencode/plan/kinnee-roadmap/reports/211-cold-storage-design.md` (ред. 2, решения Q1–Q8 от 31.12.2026). Слои (D2): `lib/repository/cold/` (контур + формат + крипто) и семейство `ColdBlobProvider` — тонкие адаптеры над облаками (WebDavBlobProvider/S3BlobProvider/FileBlobProvider — PR-3/4/5). **Холодный контур — НЕ `RemoteStorage`** (не документный синк-транспорт) и не MeshStorage: общий код — в repository, транспорт — пути-байты, ни моделей, ни репозитория; ColdBlobProvider — блоб-провайдер ХОЛОДНОГО контура (шифрованный CAS-архив), не рабочее и не локальное блоб-хранилище (`CaptureAudioStore`). Все четыре транспорта тёплые; холодный контур от их выбора не зависит (снапшот несёт карту «домен → хранилище», `domainStorages`); Supabase/Appwrite как блоб-хранилище НЕ используем (был бы пятый `RemoteStorage` с сырыми методами).

- **Инварианты I1–I9 (D-разделы 5):** локальные данные контур не трогает никогда (I1); курсоры двигаются только после read-your-write публикации (I2); любой блок до расшифровки сверяется с хэшем имени (I3); ни один путь не пишет в облако plaintext, кроме имён манифестов и размеров (I9). Секреты (MK, креды облаков) — `SecretStore` per-user (secure storage — PR-3), в Isar только метаданные (`CloudAccountMeta`).
- **Формат блока `KCB1`** (`cold_format.dart`, D5): magic, версия `kColdFormatVersion = 1` (новее — fail-closed, как замок схемы), AAD = заголовок [0..56), zlib до шифрования (`package:archive`), имя = hex SHA-256 файла → `cas/ab/<hash>.blob`. Детерминированный nonce = HMAC-SHA256(nonceKey, kind‖plaintextHash)[0..12] (D6): неизменные корзины при компакции не перезаливаются; манифест — случайный nonce.
- **Ключи** (`cold_keys.dart`, D6/D11): MK — случайные 256 бит, один на пользователя; обёртки в манифесте — фраза (Argon2id m=64 МиБ t=3 p=1 / PBKDF2 web) и recovery key (Crockford 13×4) — ОБЕ отдельны от секрета входа (решение Q3, опции нет). Подключи — HKDF-SHA256, salt `kinnee.cold.v1`, info `data`/`nonce`.
- **Типы `CloudAccountMeta`/`ColdStorageEntry`** — op-items `OperationalBox` (`cold.account.*`/`cold.entry.*`), по чек-листу шага 22, но **синком не ездят** (D1: чтение `models/$mid` открыто любому аккаунту — метаданные копии в RTDB не едут; новое устройство узнаёт о копии из самого облака). В `kAllowedParentTypes` не входят, parents не несут.
- **Read-примитивы** `LocalStorage` (дизайн 4.2): `forEachCurrentModel` (строки historyIdx==0 как хранятся — байт-стабильность дедупа), `readRegistryTail(packedTo)` (головы + хвосты реестров), `historyWindowIds()` (pending-сигнал, Ф15). Зеркало обязано в `test/testing/memory_local_storage.dart`.
- **OperationalBox — upsert по name** (PR-2, ревью #240): `setOperational`/`storeOpItem` переиспользуют id существующей строки (раньше append-only — контур писал `cold.state` каждый цикл, box рос неограниченно, а `findFirst()` читал СТАРЕЙШУЮ строку). Читатели op-ключей всегда получают последнее значение.
- **Манифест v1** (`cold_manifest.dart`, D9): истина — неизменяемые `manifests/<seq>-<hash>.enc` (CAS), `manifest.enc` — кэш-указатель (D4). Слияние коммутативно: дедуп deltas по `key`, pending по `by`, snapshot max seq. `relay: []` — этап 2, не наполнять (R17).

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
