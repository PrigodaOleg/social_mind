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

## CI/мерж (памятка)

- Maven Central троттлит GitHub Actions-раннеры (HTTP 429 на kotlin-*.pom):
  тяжёлые Gradle-джобы (e2e-android и т.п.) нуждаются в прогреве кеша Gradle
  (`flutter build apk --debug` с ретраями) и кешировании `~/.gradle` между
  запусками — см. шаги «Warm up Gradle dependencies» и «Cache Gradle» в
  `.github/workflows/dart.yml`.
- Мерж PR с branch protection: CI зелёный ещё не значит «мержится» — protection
  может требовать approving review (автор сам себе апрув оставить не может).
  Решение о мерже с `--admin` или ожидание ревью — согласуется с пользователем.
- Cloudflare Pages через `wrangler pages deploy`: проект НЕ создаётся
  автоматически — первый деплой падает с `Project not found [8000007]`.
  Перед деплоем нужен идемпотентный шаг `pages project create <имя>
  --production-branch=main` с `continue-on-error: true` (см.
  `.github/workflows/deploy-landing.yml`). Секреты
  `CLOUDFLARE_API_TOKEN` (Pages: Edit) + `CLOUDFLARE_ACCOUNT_ID`.
- Ветка для PR должна отходить от свежего `origin/main` (сначала `git fetch`
  + проверка `merge-base`): воркфлоу по заданию пользователя может стоять в
  корне монорепо, а локальный HEAD содержать чужую незакоммиченную в main
  работу — иначе в PR уедут чужие коммиты (кейс PR #85, починено ребейзом).
- Cloudflare-зона kinnee.app: **HTTP/3 (QUIC) выключен специально** — часть
  сетей РФ (bliz.co, мобильные операторы) блокирует UDP 443, а браузерный
  кэш alt-svc (живёт до суток) продолжает вести клиентов по h3-маршруту,
  и сайт «висит» даже после выключения. Не включать обратно без проверки
  из РФ-сетей; ECH тоже выключен (диагностика 05.12, кейс web.kinnee.app).
- Деплой web.kinnee.app — `deploy-pages.yml`, самодостаточный: собирает
  web-бандл заново при push в main и деплоит в одном ране (custom domain
  GitHub Pages, base-href "/"; сети РФ рвут крупные ответы Cloudflare,
  поэтому Pages/Fastly, лендинг kinnee.app остался на Cloudflare).
  НЕ возвращаться к cross-run схеме «артефакт из PR-рана + re-upload»:
  там и race «CI завершился до Merge» (деплой навсегда скипался — кейс
  05.12), и дубликаты артефакта github-pages при rerun упавшего рана
  («Multiple artifacts named github-pages» — кейс 06.12). В текущей схеме
  перезапуск безопасен (`overwrite: true` у upload-artifact), транзиентные
  фейлы deploy-pages ретраятся в том же ране (3 попытки).
- TestFlight (iOS) публикуется ОСОЗНАННО, не на каждый мерж в main
  (решение 11.12): `ios-testflight.yml` срабатывает только на push в
  `release/testflight` или ручной dispatch (Actions → iOS TestFlight,
  ветка в UI — должна содержать файл воркфлоу, т.е. браться от свежего
  main). Чтобы опубликовать готовую фичу: мерж `main -> release/testflight`
  или dispatch. Секреты: APPSTORE_ISSUER_ID / APPSTORE_KEY_ID /
  APPSTORE_P8_BASE64 + CLOSERS_IOS_*; подпись облачная (API key, роль
  «Администратор» — у «Менеджера приложения» облачная подпись не может
  создать distribution-сертификат), -allowProvisioningUpdates; заливка —
  fastlane pilot (ios/fastlane/Fastfile; каталог именно fastlane, не fast).
- Краш iOS-приложения на устройстве: сначала смотри `build_version` в
  `.ips` — локальный билд получает номер из pubspec (1.0.0+1 → «1»),
  CI-билд — run_number воркфлоу («4» и далее). Так различают, ЧЕЙ билд упал.
  Debug-сборка Xcode 16+ НЕ запускается с иконки (без отладчика): Swift-код
  вынесен в `Runner.debug.dylib`, краш `swift_getObjectType` в
  `GeneratedPluginRegistrant` (кейс 12.12: «приложение падает на iPhone» —
  это был старый локальный debug-билд, TestFlight Release в порядке; под
  ios-deploy/lldb тот же билд работал — маскировало проблему). На устройство
  «для пользования» ставить только Release (`flutter build ios --release` +
  ios-deploy) или TestFlight; debug — только под flutter run/attach.
- Foreground-показ пушей на iOS делает сам firebase_messaging —
  `setForegroundNotificationPresentationOptions(alert/badge/sound: true)`
  (по умолчанию все false — пуши при открытом приложении молча не
  показываются). Локальный show из `onMessage` НЕ помогает: firebase_messaging
  перехватывает delegate UNUserNotificationCenter и возвращает пустые
  presentation options для чужих (локальных) уведомлений — iOS подавляет их
  без ошибок («request added, hasError: 0», а баннера нет). Локальный показ
  оставлен только для data-only сообщений (кейс 12.12, пуши №3–№6).
- Foreground notification-пуши на Android — противоположность iOS:
  firebase_messaging в форграунде их НЕ показывает (система показывает
  notification-пуши только в фоне), поэтому в `onMessage` на Android
  notification-пуш показывается локально через `flutter_local_notifications`
  (иначе пуш при открытом приложении молча теряется: dumpsys notification
  новой записи не создает; кейс 12.12, POCO HyperOS / P20 EMUI). На iOS тот
  же локальный show дал бы дубль баннера.
- Офлайн-первый логин: выведенный из секрета hashed_password персистится ДО
  `createUserAndAuth` (сеть могла упасть), а `authRemoteStorages` при
  `user-not-found` создает учетку тем же паролем — иначе пользователь,
  созданный офлайн, навсегда остается без аутентификации RTDB: строгие
  правила БД режут и синк, и запись push_tokens (Permission denied; кейс
  12.12, P20: логин при выключенном Wi-Fi).
- RuStore Push Kit (устройства без GMS, кейс 12.12): провайдеры пушей —
  реестр `PushProvider` в `lib/notifications/` (gms = FCM, rustore = RuStore;
  каждый доступный провайдер пишет свой токен в RTDB `push_tokens/<uid>/<deviceId>`
  с полем `provider`, отправитель выбирает канал по этому полю; записи без
  поля = gms, легаси). Провайдер rustore включается только
  `--dart-define=RUSTORE_PROJECT_ID`; без него (CI!) в манифесте пустой
  project_id — проверено, `RuStorePushClientInitProvider` НЕ крашит (пустое
  значение безопасно). ID проекта не секрет, но лежит и в GH-секрете
  RUSTORE_PROJECT_ID; S2S-токен отправки — GH-секрет RUSTORE_SERVICE_TOKEN
  (POST https://vkpns.rustore.ru/v1/projects/<ID>/messages:send, Bearer,
  формат как FCM legacy; чужой/фейковый токен → «not a valid FCM registration
  token»). Грабли сборки: pushclient 7.6.0 тянет androidx.work 2.7.1, и на
  старте краш «Failed to create an instance of androidx.work.impl.WorkDatabase»
  (AYYA Android 11) — лечится work-runtime-ktx 2.11.2 в `android/app/build.gradle`
  + keep-правило `-keep class androidx.work.impl.WorkDatabase_Impl { <init>(); }`
  в `proguard-rules.pro` (R8 full mode срезает no-arg конструктор, создаваемый
  рефлексией; сборки Android без этих двух правок падают при запуске).
  Foreground-семантика RuStore — как iOS, а не как FCM-Android: notification-пуш
  SDK показывает САМ (в т.ч. форграунд, канал `ru.mail.vkpns.default_notification_channel`),
  локальный show даст дубль; data-only по-прежнему показываем сами.
  Флаг `PushMessage.displayedByProvider` разводит эти случаи. Условия работы
  канала: RuStore установлен/поддерживает пуши/авторизован + фон разрешен
  (`RustorePushClient.available()`); подпись APK должна совпадать с SHA-256,
  зарегистрированным в консоли RuStore (наши — debug-ключ; CI-подпись раннера
  токен НЕ получит). Плагин flutter_rustore_push → проект из своего nexus
  `nexus-external.vkteam.ru`; JVM-конфликт плагина (1.8 vs 21) решен хуком
  KotlinCompile в корневом `android/build.gradle`.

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
- `docs/ai/05-build.md` — сборка, flavors, переменные окружения, кодогенерация, тесты, CI — с точными командами.
- `docs/ai/07-glossary.md` — доменные термины проекта и их соответствие классам в коде.
- `docs/ai/08-supabase-setup.md` — настройка облачного проекта Supabase: создание проекта, миграции, ключи, realtime, RLS и стоимость.
- `docs/ai/09-fcm-setup.md` — настройка Firebase Cloud Messaging: кабинеты Firebase/Apple, APNs, платформенная поддержка, отправка и тест пушей.

## 7. Доменные термины

- `Model` — базовый класс всех сущностей (`id`, `children`/`parents`-связи, `sync`).
- `Domain`, `User`, `Task` — конкретные модели, наследники `Model`.
- `Registry`/`Transaction` — журнал изменений модели для разрешения конфликтов синхронизации.
- `Repository` — фасад, объединяющий локальное и удалённое хранилище, точка входа для UI/BLoC.
- `LocalStorage`/`RemoteStorage` — абстракции хранения (Isar / Firebase Realtime Database).
- `SyncStatus` — состояние синхронизации модели (`synced`/`syncing`/`no`).
- `NavStackEntry` — элемент сохранённого стека навигации (декларативный роутер).
- rebase/merge conflict — процедура слияния локальных и удалённых изменений модели.

## 8. Гочхи Flutter UI (таймлайн)

- `Positioned` обязан оборачивать `GestureDetector`, а не наоборот: ParentData из Stack
  проходит только через компонентные виджеты; вложенный в GestureDetector `Positioned`
  падает при монтировании (`ParentData is not a subtype of StackParentData`). В widget-тестах и
  голден-тестах это выглядит как «не спозиционировано», а в release ломает весь слой
  канвы (серый оверлей) — золотые тесты чистые, release сломан. Доверять release+logcat,
  а не голденам.
- Фоновым `Positioned.fill` + `CustomPaint` на Stack, поверх которого лежат тапабельные
  блоки, нужен `IgnorePointer`: default `CustomPainter.hitTest` возвращает true и слой
  глотает тапы у блоков под собой (симптом: тап по блоку «не работает» без исключений).
- Ветвление виджета, лежащего прямым ребёнком канвы Stack'а, НЕ должно возвращать
  bare `SizedBox.shrink()`/`Container()` — только `Positioned` (можно нулевой размер).
  Non-positioned ребёнок переключает RenderStack с `constraints.biggest` на
  «max ширины non-positioned детей» → канва схлопывается в нулевую ширину, Column
  (crossAxisAlignment center) центрирует её, и весь контент (Positioned, Clip.none)
  рисуется от центра вправо на пол-экрана. Воспроизводилось и тапом по дню ≠ сегодня
  (`_NowLine`), и сменой режима пинчем/упором (`_SmartGapBlock` при высоте окна < 40 px),
  а widget-тесты чистой цепочки Column→Expanded→SV это не ловят (там Tight-ширина).
  Страховка: `SizedBox(width: double.infinity)` вокруг канвы Stack'а — тугая ширина
  делает Stack иммунным к non-positioned детям.
- Release-дебаг на устройстве: фреймворк-исключения видны только в
  `adb logcat -d | grep flutter`; debugPrint работает и в release. Бисект слоёв канвы —
  временно отключать слои Stack по одному и смотреть скриншот+logcat.
  Диагностика раскладки в release: лог `RenderBox.localToGlobal` + размеры цепочки
  предков (`box.parent` до 10-20 уровней) в postFrameCallback — tree-shaken `toString`
  у Offset/Size в AOT печатает «Instance of ...», форматировать dx/dy вручную.
- Упор-жесты (overscroll pull) на канве таймлайна, три корня мёртвой логики:
  (1) при `BouncingScrollPhysics` во время драга `OverscrollNotification` НЕ приходит —
  позиция свободно выходит за границу, упор виден только как `ScrollUpdateNotification`
  с `pixels` вне диапазона; (2) короткий контент (min == max, день не вмещает скролла)
  с чистым Bouncing отказываюсь от ЛЮБОГО драга (`shouldAcceptUserOffset == false`) —
  ни скролла, ни нотификаций; нужен `AlwaysScrollableScrollPhysics(parent: Bouncing)`;
  (3) `scrollDelta` за границей фрикционно демпфируется до ~0.5 px на событие —
  копить порог из него нельзя, брать сырую дельту пальца `dragDetails.delta.dy`
  (+ мёртвая зона 1 px ТОЛЬКО против направления жеста `_isPullCounterNoise`:
  шум назад игнорируется и не сбрасывает накопление, но дельты СВОЕГО
  направления обязаны копиться — прежний гейт `delta.abs() >= 1` отбрасывал
  ВСЕ события медленной тяги, и ни день, ни режим по ней не достигали
  порогов 60/140; A15-регрессия f730a64). Обновления БЕЗ `dragDetails` (откат пружины, баллистика
  после отпускания) упором не считаются — обратный ход пружины успевал переключать
  режим/день обратно. Образец: `_handleDayPull` в `life_timeline_screen.dart`.
- Инверсия упора (семантика календаря, ФИНАЛЬНАЯ): `dayDelta = -sign` в
  `_processPullDelta` — упор ВВЕРХ (палец вверх у нижней границы) = СЛЕДУЮЩИЙ
  день, упор ВНИЗ = ПРЕДЫДУЩИЙ. Режим не менялся: вниз → «Сжатый», вверх →
  «Шкала». История: семантика менялась несколько раз (вниз=следующий →
  вверх=следующий); если у пользователя «неправильное направление» — это
  финальная семантика, менять только по явной просьбе.
- Слайд дня: смена дня по упору/тапу скраббера — плавный слайд 350ms
  easeOutCubic (`_startDaySlide`/`_endDaySlide`/обёртка AnimatedBuilder в
  `_buildTimeline`, pageKey 'personal'). Уходящий день строится ОТДЕЛЬНОЙ
  канвой через `_dayBuildOverride` в `_dayStart` + `_resolve()` под ним
  (pageKey 'slide-out', свой контроллер, смещение восстанавливается
  Transform.translate — initialScrollOffset за границами чужой раскладки
  даёт assert). Направление слайда = направлению жеста: упор ВВЕРХ — текущий
  день уезжает ВВЕРХ, следующий въезжает СНИЗУ; тап по дню правее текущего
  в скраббере — слайд «вверх», левее — «вниз», по текущему — ничего.
  `debugSetViewedDay` — мгновенно, БЕЗ анимации (тестовый вход); во время
  слайда `_handleDayPull` отдыхает (return false). Слайд «съедает» ЖИВОЙ
  драг: смена дня перестраивает канву, старый скроллбл уходит из дерева,
  драг умирает вместе с ним — режим по упору в том же жесте недостижим,
  только отдельной тягой. Тесты «живой драг за границу» и «откат пружины»
  построены на этом: 1-й жест — смена дня (режим остаётся «Сжатым»),
  режим — 2-й жест/тестовый ввод; на краях недели (Пн/Вс, смена дня
  невозможна) живой драг доживает до порога режима — тест «откат пружины»
  ставится на воскресенье.
- Бесшовный лист (итерация 4, item 7): живой драг за границу дня — соседняя
  канва строится лениво (`_buildNeighborTimeline`, pageKey 'slide-out',
  `_dayBuildOverride`) и ставится ОВЕРЛЕЕМ — Positioned-ребёнком В КОНЕ
  канвас-Stack (Stack с Clip.none; добавление в конец сохраняет элементы
  существующих детей → живой драг не умирает; SizedBox(height: canvasHeight)
  обязателен — канва это Column с Expanded, unbounded height = краш).
  Движение обеих канв за пальцем — НАТИВНОЕ (Bouncing rubber-band), ручной
  трассировки нет: `_dayDragOffset` — накопитель порога из сырых дельт
  пальца, НЕ геометрия. Прежняя схема «ClipRect-обёртка вокруг timeline +
  анимация offset» ПРОВАЛЬНА: обёртка пересоздаёт элемент
  SingleChildScrollView посреди драга (reparent) → позиция умирает → день
  не коммитится, тесты виснут. Коммит — только на отпускании
  (`_settleDayDrag`): за порогом 60px — `_switchDayTo` (существующий слайд
  350ms, `_viewedDay` коммитится им же), ниже — сброс, откат делает родная
  пружина; день НЕ коммитится посреди живого драга. Widget-тесты живого
  драга: ScrollEnd после `gesture.up()` в fake_async НЕ приходит (баллистика
  без velocity-трекинга не стартует) — отпускание в тестах = `debugPullEnd()`
  (тот же `_settleDayDrag`, что ScrollEnd-ветка); `_viewedDay` коммитится
  нормализованной полуночью — raw `DateTime.now()` в тесте нормализовать.
- Коллизии карточек/пилюль таймлайна: карточки НИКОГДА не наезжают, пилюли при
  коллизиях пересекаются, общая область — контрастный цвет (инверт среднего
  оттенка пары, `collisionZoneColor`), граница соседних карточек = ЦЕНТР
  пересечения их пилюль, иконка пилюли не попадает в зону (спускается ниже,
  clamp к низу капсулы). «Шкала»: движок `lib/timeline/collision_layout.dart`
  (resolveScaledCollisions) режет карточки, пилюли остаются время-истинными,
  prep-карточка — полноправный кусок в цепочке (prepHeight = cardTop − prepTop,
  НЕ bottom − prepTop — этот bug давал prep-карточку высотой в полдня).
  «Сжатый»: упаковщик `_packPersonalBlocks` растягивает пилюли смежных
  коллайдеров навстречу друг другу (pillTop/pillBottom в override, зона = 12px
  вокруг середины зазора), карточки пакованы последовательно. Движок чистый
  (без Flutter-виджетов) — юнит-тесты `test/timeline/collision_layout_test.dart`;
  пейнтер рисует зоны и опускает иконки (LifeAxisPainter.collisionZones).
  Free-карточки в «Шкале» (итерация 4, item 5): строятся ПОСЛЕ движка и
  клампятся к фактическим границам его карточек; верх rect события в UI —
  prep-зона (`prepTop ?? cardTop`), растянутая min-height карточка коллайдера
  заезжает в соседний free-слот; событие, НАЧИНАЮЩЕЕСЯ внутри free-интервала
  (занятость шире timeRange), режет его bottom до `prepTop`/`cardTop` события;
  слот мельче minCardHeight после резки не рисуется. Fallback «рисовать от
  naturalTop без клампа» запрещён — это и есть наезд.
- Дедупликация меток времени (колонка x 0..52): раскладка —
  `pillLabelLayout` в collision_layout.dart (видимость + `dy`-сдвиг +
  `suppressedAxis`); экран считает её в `_buildPersonalCanvas` ДО пейнтеров
  и раздаёт: LifeAxisPainter.timeLabels (готовые метки с dy),
  HoursPainter.hideHourLabelsAt (линия часа остаётся, метка — нет),
  boundary-метки фильтруются по индексам suppressedAxis. Совпадение текста
  (час+минута) → подавление осевой; разные тексты в пороге 12px → сдвиг
  (кандидаты = ось ± labelHeight), нет свободного Y → метка пилюли скрыта,
  скрытая/сдвинутая метка НЕ подавляет осевую. Геометрия пилюли: top =
  layout.pillTopY, height = (pillBottomY − top).clamp(30, ∞).
- IconButton с `tooltip:` создаёт Tooltip со своим LongPressGestureRecognizer — он съедает
  внешние долгие тапы по кнопке (арена). Долгий тап = отдельный GestureDetector снаружи,
  tooltip не ставить.
- Недельный скраббер дока — ленивый PageView с КОНЕЧНЫМ itemCount (`_kWeekAnchor*2+1`):
  бесконечный ленивый builder даёт бесконечный maxScrollExtent и роняет _TabSnapPhysics
  (она округляет его в createBallisticSimulation → Infinity toInt). Подписи дней —
  `shortWeekdayLabel` (week_strip.dart, intl, точка снимается); неделя от
  `MaterialLocalizations.firstDayOfWeekIndex`.
- Тап по дню скраббера/календаря и упоры дня — БЕЗ недельного гарда (фидбек:
  свайпы дня обязаны работать между ЛЮБЫМИ соседними днями, Пн ↔ Вс соседних
  недель). Гард удалён из `_switchDayTo`/`_processLiveDayDrag`/`_handleDayPull`;
  режим-переключение упором вытеснено пинчем (смена дня возможна всюду и
  съедает порог 60 первым; порог 140 остался только в пороговом пути
  `_processPullDelta` — clamping-физика/debugPullOverscroll). Лента недель
  следует за днём сама (dock didUpdateWidget → `_syncWeekPage`). Точки
  скраббера — `_weekEventCounts` (отдельный resolve с недельным окном, кэш
  по (контекст, weekStart), сброс при мутациях графа).

- Тонировка энергии под free-карточками: EnergyBackgroundPainter получает
  suppressRanges (интервалы free-карточек) и НЕ рисует тонировку свободных
  слотов внутри них — полупрозрачная карточка (alpha 0.45) пропускала полосу
  на всю ширину канвы, правее края карточки оставалась «бежевая полоса».
- Коллайдеры ВПЛОТНУЮ (Сжатый): упаковщик `_packPersonalBlocks` ставит
  коллайдер на `cursor` БЕЗ blockGap (инвариант границы == центру зоны без
  «висячих» 10px), помечает предыдущий блок `flushBottom` — `_EventCard`
  убирает нижний container-margin 3px, иначе геометрическая стыковка
  оставляла визуальную щель. Неколлайдеры — как раньше (blockGap 10).
  ИСКЛЮЧЕНИЕ — prep-стопка (семантика «А», утверждена рисунком): событие B
  с prep-буфером, САМО СОБЫТИЕ пересекается с предыдущим A («Разбор записи»
  18:00–19:30 → prep «Дорога в студию» 18:20–19:00 → «Репетиция» 19:00).
  Головка B честна по времени — НЕ тянется вверх (совпадает с соседними
  нитями); карточки стопки «серая → prep → красная» с обычным blockGap 10
  (prepStack в упаковщике, prepTop = cursor + blockGap — обратный расчёт
  top − prepMin давал двойной зазор). Пилюля A продолжается вниз ВНУТРЬ
  пилюли B на 24px (`pillExtended: true`, растяжка — в ОБЩУЮ карту
  overrides, чтобы общая колонка меток видела её): линза пересечения
  серой∩красной капсул = стандартная одинарная коллизия (24px, «!» в
  центре). Prep-пилюля красится ЦЕЛИКОМ: вторая зона [prepTop,
  prepTop+prepHeight] ширины prepPillWidth — её PathOps-пересечение с
  серой капсулой даёт ровно её сам («!» по центру prep). Две зоны одного
  range-ключа — тап-цели обе ведут в шторку. Метки Сжатого — КАЖДЫЙ
  транзиент стопки: prep-старты добавлены в `_drawnBoundaryMoments` /
  `_isDrawnBoundary` / yForMoment («18:20»); у pillExtended-события конец
  метится по низу ПИЛЮЛИ (labelSpans не клампятся к карточке), метки
  19:00/19:30 монотонны по Y.
- Классическая prep-коллизия (П16, семантика пользователя): события НЕ
  пересекаются, prep-буфер B заходит в предыдущее A («Занят» 17:30–18:45 ∩
  prep «Дорога в студию» 18:20–19:00). Стопка ВРЕМЯ-ИСТИННА, растяжек нет:
  серая пилюля A = [yFor(a.start)..yFor(a.end)] (`pillTimeTrue: true`, низ
  выступает ниже компактной карточки), prep-пилюля B = [yFor(prepStart)..
  головка красной] (`prepPillTop/prepPillBottom`), пилюля B не трогается.
  4 транзиента в хронологии = хронологии Y: верх серой → верх prep → низ
  серой → низ prep (= стык с красной карточкой = её головка). Зона =
  ЧЕСТНАЯ линза PathOps-пересечения нарисованных капсул [18:20..18:45]
  ширины prepPillWidth с флагом `timeTrue: true` — центр зоны = середина
  пересечения и НЕ обязан совпадать с границей карточек (инвариант
  «граница == центр зоны» на timeTrue-зоны не распространяется); прежняя
  синтетическая зона [bc±12] с дотягиванием prep-капсулы вверх до зоны
  (хаки в обоих пейнтерах) давала КРУГ внутри серой пилюли. Карточка
  события — головкой на yFor(старт) (если влезает: headY ≥ cursor и
  headY − prepMin ≥ cursor, иначе fallback в цепочную позицию), prep-
  карточка — от clamp(середины зоны, cursor, top−prepMin) до неё ВСТЫК
  (без blockGap); cardTop = yFor(старт) не ломает «пилюля = карточке»
  красной — её пилюля по-прежнему компактная. Геометрия время-истинна и
  не зависит от нити — пишется в ОБЩУЮ карту overrides (prep Д/О/Л
  синхронны по построению), копии layout'ов (flushBottom, prepStack-A)
  обязаны переносить prepPill*/pillTimeTrue. Метки: «18:45» от низа
  время-истинной пилюли (labelSpans не клампят pillTimeTrue), «18:20» от
  prepPillTop ?? prepTop.
- Слайд дня — «жёсткий лист»: `daySheetSlideGeometry` (coordinate_mapper.dart,
  чистая, юнит-тесты) возвращает (travel, inStart): обе канвы едут ОДНО
  расстояние travel, старт въезжающей = шов уходящей на момент отпускания
  (slideFrom = scroll-смещение за границей при живом драге / любое при тапе).
  Перезапуск слайда с нуля давал device-баг «новая страница выезжает вслед за
  старой, исчезает и приезжает с противоположной стороны». Деструктуризация
  именованного record — `final (:travel, :inStart) = ...`.
- Колонка меток времени: метки (часовые, boundary, пилюльные) центрируются
  по `TimelineGeometry.timeLabelX(w)` — центр между краем экрана и левым
  краем пилюли (axisX − pillWidth/2 = 43). Старый right-align к
  timeColWidth−6 = 46 заходил на пилюлю на 3px (device-баг «метки наезжают
  на пилюли»). Дедуп pillLabelLayout (Y-логика) не тронут.
- Сжатие free-слотов (итерация 6): порог сжатия личного Сжатого канваса —
  30 мин (`_makeMapper(personalCanvas:)` → `compressThreshold: 30`), слоты
  30–90 мин («Свободно 1 ч 10 мин») сжимаются в сегмент 56px, как события;
  групповой вид и Шкала — прежние 90 мин. Два разных порога: у маппера
  (`compressThreshold`) и у селектора слотов (`freeTimeIntervals` minFree 30) —
  править ВМЕСТЕ с `_boundaryMoments` (личный 30 / групповой 90), иначе
  boundary-метки расходятся с сегментами.
- Упаковщик Сжатого — курсор = истина: top блока = `cursor + blockGap`
  (коллайдер — `cursor`), НЕ `max(natural.top, cursor + blockGap)`.
  max подпускал real-scale огрызки busy (recovery 20 мин) между сжатыми
  сегментами — после free-карточки оставался зазор ~22px вместо 10.
  Canvas подрастает через `extra = (cursor − naturalBottom).clamp(0, ∞)`.
- Коммит дня — на отпускании пальца (onPointerUp в Listener, ветка
  `_handlePinchPointerUp` при `_activePointers.isEmpty`): `_settleDayDrag`
  ДО `_settleOverscrolledControllers` (шов = scroll-смещение за границей
  до отката). ScrollEnd приходит только после баллистики/отката (~0.5 c) —
  коммит по нему давал device-лаг «страница возвращается, потом соседняя
  выезжает». `_settleDayDrag` сам сбрасывает аккумуляторы — повторный вызов
  из debugPullEnd/ScrollEnd безвреден.
- Тесты упоров/дней НЕ привязывать к дню хоста. Недельного гарда больше нет
  (смена дня работает через границы недель) — якорь дня влияет только на
  наличие демо-данных в канве. Направление живого драга выбирать от
  `weekday != sunday` лишь ради соседа с данными; краевые кейсы (Пн вниз →
  Вс прошлой недели, Вс вверх → Пн следующей) покрыты тестами напрямую.
- Тап по карточке события ВСЕГДА открывает шторку деталей (`_showEventDetails`),
  разворота карточки по тапу больше нет (`onToggleExpanded: null`, device-фидбек:
  разворот работал только на >90 мин карточках — непоследовательно; шторка —
  правильное поведение). Тест «prep не раскрывает родителя» теперь ждёт шторку.
- Free-карточки: Positioned.left = contentLeft − badgeSize/2 + 1 (внутренний
  margin 12 даёт визуальный край ровно как у карточек событий); прежний
  contentLeft − axisX наезжал на нить состояний. Вторая строка карточки —
  интервал времени «09:50–11:00».
- Градиент нити состояний — остановки через `mapper.yFor` (LifeAxisPainter
  shaderStops; ParticipantThreadPainter._paintMapped): в Сжатом часовые
  stop'ы едут по сегментам, иначе цвет расходится с карточками («синий тянется
  далеко после карточки сна»). `threadBottom` (низ последнего контента дня:
  пилюли/layout.bottom/free-карточки/сон) обрезает пустой хвост нити.
- Нить состояния — факт/прогноз (семантика пользователя): прошлые состояния
  известны по введённым статусам, будущее ТОЛЬКО предсказывается —
  ниже «сейчас» нить пунктиром (штрих 5px, зазор 4px, alpha 0.55), выше —
  сплошная. ЖИВОТ в двух пейнтерах синхронно: `LifeAxisPainter.nowMoment`
  (личная ось, разрез слота на drawLine до nowY + dashed-ректы) и
  `ParticipantThreadPainter` (нити группового вида, сегментный путь через
  mapper — сегменты после nowY рисуются paintDashed). Пиксель-тест пунктира:
  штрих закрашен, зазор (5..9px от nowY) прозрачен.
- Скрытые события группового вида = СЕРЫЙ + КОСАЯ ШТРИХОВКА (device-фидбек):
  карточки — `_MaskedEventCard` (DiagonalHatchPainter); пилюли выделенной
  нити — `ParticipantThreadPainter.maskedColor` (palette.textSecondary):
  та же геометрия pillWidth/pillRadius, серая заливка 0.12 + обводка 0.45 +
  штриховка 0.28, БЕЗ иконки. Без maskedColor (невыделенные нити) — узкие
  капсулы alpha 0.25 + штриховка, как раньше.
- Переход к ПРЕДЫДУЩЕМУ дню (motion < 0) открывает его КОНЕЦ: postFrame
  jumpTo(maxScrollExtent) в `_startDaySlide` — дни склеены швами, шов
  предыдущего дня на верхнем крае текущего. Следующий день — с начала.
- Пересечение prep-буфера события с предыдущим событием — ТОЖЕ коллизия
  (Сжатый упаковщик: prepStart < prevEventEnd; зона растягивания пилюль по
  bPrepStart < a.end). Маскировать нельзя: в Шкале режет движок, в Сжатом
  зона коллизии + вплотную упаковка.
- Слайд дня motion<0 (предыдущий день, открыть КОНЦОМ): въезжающая канва
  живёт в боксе min(вьюпорт, контент) — бокс высотой канвы убивал
  maxScrollExtent скролл-вью (оставался max = 24px паддингов), и
  postFrame jumpTo(max) в `_startDaySlide` ставил день в НАЧАЛО (в Сжатом
  незаметно: контент короче вьюпорта, max=0; в Шкале видно). После снятия
  слайд-обёртки — нормализация в `_endDaySlide` (postFrame jumpTo(max)).
- Высота личной канвы = КОНТЕНТНАЯ (contentBottom: пилюли/layout.bottom/
  free-карточки/сон), а не 24h: `paintLimit` пейнтеров (Hours, EnergyBg,
  LifeAxis threadBottom) режет сетку/метки/тонировку/нить, `_NowLine`
  не рисуется ниже контента. «Конец дня» у нижней границы вьюпорта.
- Тест-гоча упоров: ПРЕДЫДУЩИЙ день = драг ВНИЗ у ВЕРХНЕЙ границы
  (`debugScrollToBoundary(bottom: false)`); у нижней границы драг вниз
  уходит ВНУТРЬ диапазона (не overscroll) — день не сменится.
- Зона коллизии: ширина = ширина САМОЙ УЗКОЙ из встретившихся пилюль —
  prep-коллизия (события не пересекаются, prep B заходит в A) → 24px
  (prepPillWidth), иначе 30px; zone.width растёт из `_packPersonalBlocks`
  (device-фидбек «зона шире пилюли дороги»).
- Осевые boundary-метки Сжатого: HoursPainter получает ГОТОВЫЕ
  (text, y), а не моменты — экран считает y по УПАКОВАННЫМ позициям
  (событие — верх/низ пилюли, free-карточка — её границы, сон — сетка
  маппера); сеточный yFor расходился с упакованными пилюлями > 12px,
  дедуп не срабатывал, осевая «19:00» рисовалась на сеточном месте ниже
  пилюли репетиции (device-фидбек «после репетиции метка 19:00»).
  Метка КОНЦА дня «00:00» клампится к низу контента (threadBottom):
  сеточная позиция конца суток всегда за paintLimit, без клампа день
  «заканчивался в 21:30 вместо 00:00».
- Слайд дня при малом шве: `daySheetSlideGeometry(minTravel:)` — экран
  передаёт max(вьюпорт, канва); пробег = max(шов, minTravel). Без него
  мелкий упор при короткой канве (Сжатый) оставлял уходящую ВНУТРИ
  вьюпорта — резкое исчезновение на конце слайда, въезжающая появлялась
  скачком (device-фидбек). Тест на travel: natural travel = шов
  (outHeight−slideFrom / inHeight+slideFrom), НЕ «шов 30px при вьюпорте
  800» — шов включает высоту канвы, minTravel срабатывает только когда
  шов < вьюпорта. [ОТМЕНЕНО, Полировка 5]: minTravel = max(вьюпорт, канва)
  ЛОМАЛ склейку шва при отпускании живого драга — въезжающая стартовала на
  travel (за экраном), между канвами дыра travel − шов весь слайд: сосед,
  ехавший за пальцем, исчезал у шва и переезжал с края («резкое появление
  страницы»). Финальная геометрия: travel = шов ВСЕГДА (minTravel: 0),
  уходящая уезжает ровно за экран (шов = её видимая часть), а при motion<0
  inBoxH = ВЬЮПОРТ (не min(вьюпорт, контент)) — тогда и в motion<0 уходящая
  уезжает целиком, полосы-хвоста под въезжающей нет.
- Линия «сейчас» в Сжатом — УПАКОВАННЫЙ маппинг `packedNowY` (интерполяция
  по нарисованным pillSpans/free-карточкам, вне блоков — сетка), НЕ сетка
  mapper.yFor: курсор упаковщика сдвигает блоки относительно сетки на
  ~130px, линия «сейчас» стояла в чужом месте (19:46 показывалась на
  позиции ~18:45; device-фидбек). `_NowLine` получает функцию yFor, а не
  mapper; тик 30 с едет по упакованному спану.
- Зона коллизии — ЧЕСТНОЕ пересечение НАРИСОВАННЫХ капсул
  (`collisionZonePath` = PathOps-intersect реальных RRect пилюль/prep по
  ключам зоны), НЕ RRect зоны и НЕ синтетическая линза: prep-зона 24×24 с
  RRect-радиусом w/2 — идеальный КРУГ, а линза из одинаковых капсул при
  пилюля 30 + prep 24 тоже круг, и она не совпадает с капсулами
  пиксель-в-пиксель (выглядывают каёмки; оба device-фидбека). Пейнтер
  собирает pillRectByKey/prepRectByKey (ключ = keyFor(CompressOrigin.event,
  range.start|end)) и рисует intersect двух капсул зоны (фильтр по
  вертикальному перекрытию с допуском 0.5px — prep и её событие касаются
  зоны краем). Цвет зоны = `collisionZoneColor` (инверсия капсулы) —
  потерянная строка zoneFill.color давала ЧЁРНУЮ зону. Одиночная капсула
  без пары → fallback-линза (иначе капсула перекрасилась бы целиком).
- Шов дня «бесконечный лист» (Полировка 7, семантика пользователя): жёсткая
  привязка reverse УБРАНА (решение ошибочно). Двухфазный слайд в
  слайд-обёртке: (1) motion<0 (жест ВНИЗ, предыдущий день сверху) — фаза 1:
  канвы склеены швом (travel = шов, [daySheetSlideGeometry]) и едут вниз до
  места новой (top 0); фаза 2 (только КОРОТКАЯ новая): хвост старой ниже
  шва уезжает вниз (travel2 = вьюпорт − новая), новая стоит. offset = max
  ставится СИНХРОННО в _startDaySlide (до первого кадра — без кадра-вспышки
  «кусок страницы»); (2) motion>0 (жест ВВЕРХ, следующий день снизу) —
  «стык» dDock = вьюпорт − высота старой: в живом драге короткая старая
  СТОИТ (ride-компенсация: Transform.translate(+min(overscroll, dDock)) на
  SizedBox канвы, оверлей снизу поднимается ОТ НИЗА ЭКРАНА top =
  max(canvasHeight, viewport − overscroll), после стыка обе едут вместе); на
  отпускании фаза 1 — новая едет ДО СТЫКА (p1 = newTopStart − dock, старая
  стоит), фаза 2 — обе вместе уезжают (p2 = dock, новая магнитится верхом:
  top 0). Для длинной старой dDock = 0, p1 = 0 — одна фаза, прежнее жёсткое
  поведение. _slideOverscroll (overscroll на отпускании) захватывается в
  _startDaySlide ДО jumpTo; viewportH передаётся в _buildTimeline параметром
  (constraints.maxHeight). Стартовые позиции слайда = позиции живого драга
  (непрерывность: oldTop0 = rideRel − slideFrom, newTopStart = max(outH,
  viewport − ov) + rideRel − slideFrom).

- Групповой вид = карточки личного экрана (device-фидбек): зелёные полосы
  _SyncWindowBand УДАЛЕНЫ; свободные интервалы выбранного (freeTimeIntervals
  от busyByUser: события + сон) режутся splitFreeBySyncWindows (schedule_engine,
  чистая, minFree куска 15 мин) по окнам «все свободны»: внутри окна —
  зеленоватая _CommonFreeCard «Все свободны • …», вне — обычная _FreeTimeCard
  «Свободно …»; раскладка ЕДИНЫМ последовательным проходом (entries: события +
  free-куски, sort по start, lastCardBottom push-down).
- Пилюли групповых нитей = личные (ParticipantThreadPainter): solid-заливка
  цветом события (не 0.22!), обводка 0.85, БЕЛАЯ иконка в головке; pillWidth на
  ВСЕХ нитях (невыделенные не сжимаются в узкие полосы), толще только линия
  нити выбранного (widthFree/widthBusy). Скрытые пилюли: серым + штриховка +
  ИКОНКА (Icons.visibility_off_outlined вместо badgeIconFor, цвет maskedColor)
  — «на серых штрихованных пилюлях нужна иконка (скрыто/недоступно)».
- Горизонтальный свайп вкладок «Лично/домены» — _TabSnapPhysics (pageSnapping:
  false на PageView): коммит соседней вкладки на отпускании по порогу 60px
  (= _dayPullThreshold вертикального упора), флинг > 600 px/s листает без
  порога, за границами — резинка BouncingScrollPhysics. Стандартный
  PageScrollPhysics (pageSnapping: true) требует >50% ширины без флинга —
  не использовать. Тестовая точка debugTabSnapPhysicsTestTarget().
- Принудительный сеттл пейджера/вертикальных контроллеров
  (_settleOverscrolledControllers) — ТОЛЬКО при wasPinching в
  _handlePinchPointerUp: вызов на каждом отпускании обрывал баллистику
  физик посреди жеста (свайп вкладок 100px коммитил вкладку, а постфрейм-
  снап возвращал позицию на ближайшую страницу — коммит умирал в тот же
  кадр, device-фидбек «свайп требует пол-экрана»). Обычное отпускание
  сеттлят сами физики.
- Групповой канвас = ЕДИНЫЙ пайплайн с личным (_buildTimeline, device-
  фидбек «сделать как отполировали для личного»): порог сжатия 30 мин
  (personalCanvas: true) для всех страниц, упаковщик _packPersonalBlocks
  (опц. freeSlots — куски выбранного, разрезанные splitFreeBySyncWindows,
  флаг commonFree → _CommonFreeCard), Шкала — движок resolveScaledCollisions
  в _buildTimeline (в групповом тоже), пилюли нитей и карточки выбранного
  читают ОДИН layoutForRange упакованного маппера — совпадение пиксель-в-
  пиксель, наезды невозможны по построению (ручная раскладка
  lastCardBottom в _groupCards удалена). Слайд дня/оверлей соседа/ride
  работают на ЛЮБОЙ странице: pageKey == _slidePageKey (id домена), сосед
  и slide-out строятся в контексте страницы через _buildNeighborTimeline
  (domainId). Данные нитей (участники/занятость/капсулы/prep) собирает
  _collectGroupThreads ДО раскладки — busyByUser нужен свободным кускам и
  окнам «все свободны».
- Гоча арены жестов на свайпе вкладок: горизонтальный распознаватель
  пейджера принимает драг после slop (~18px) и теряет ходы, сделанные до
  решения арены, — свайп пальцем 100px даёт ~52–66px отслеженных (на грани
  порога 60), 140px — уверенный коммит. Widget-тест свайпа: драг ≥ 140px,
  косметические overflow соседней вкладки не утверждать.
- Полировка 11 (фидбек A15): (1) нить группы клипится по контентному низу дня —
  ParticipantThreadPainter.threadBottom, значение строит _buildGroupCanvas
  (pillSpans + layoutForRange + freeCards + sleepBlocks + sleep-smartGaps по сетке
  как fallback); до этого нити рисовались до 24:00 ниже карточек.
- (2) Сетка нитей группы: threadCenter(i) = axisX + i*trackColumnWidth,
  threadsWidth = axisX + (n−0.5)*tw, шапка аватаров — отступ axisX − tw/2:
  левый край пилюли крайней нити = личные 43px. Прежний центр
  timeAxisWidth + tw/2 давал +12px вправо.
- (3) МЕТКИ — от КАРТОЧНЫХ границ, не от растянутых пилюль (личная И группа):
  в сборке строится labelSpans (top = max(pill.top, layout.top),
  bottom = min(pill.bottom, layout.bottom)) и кормится ВМЕСТО pillSpans и в
  yForMoment (осевые), и в pillLabelLayout, и в Y меток пилюль. Растянутая в
  зоне коллизии пилюля уводила конец ниже старта следующего события («18:45
  после 19:00»); кламп только осевых недостаточен — осевые и пилюльные метки
  одного момента обязаны совпасть в точку (склеятся текст-дедупом), иначе
  остаются оба вида с разъездом 12px. Метки колонки группы (boundaryLabels
  HoursPainter) = осевые + метки пилюль, слитые С сортировкой по Y — без
  сортировки «16:20» (конец звонка) вставал после осевой «16:00». Текст
  «00:00» легитимно дважды (клип сна в полночь + край дня) — сортировка
  меток по тексту неоднозначна, инвариант порядка проверять по Y в исходном
  (хронологическом) порядке списков.
- (4) Смена вкладки (_onPageChanged) сбрасывает упор-драг/слайд дня БЕЗ
  _settleDayDrag: коммит дня при свайпе вкладок и зависший оверлей соседней
  канвы давали «после нескольких горизонтальных свайпов вертикальные не
  работают, страницы шатаются». Порядок отрисовки prep-капсул НЕ менять
  (польз. подтверждён: личный вид prep-пилюли с собственной коллизией —
  эталон, групповой рисует так же).

- Групповые зоны коллизий (пилюли нитей): НЕ ключи движка (зоны карточек
  выбранного — его пересечения могут отсутствовать), а пары НАРИСОВАННЫХ
  капсул нитей по pillSpans (drawnPillSpans) + prep∩пилюля только на
  выделенной нити; ключ события = model.id, НЕ keyFor(event,start) — в
  группе разные события начинаются в одну минуту (Звонок 15:00 и Сведение
  15:00 получали один ключ, зона Димы приписывалась нити Оли, шторка
  показывала чужие заголовки); капсулы ParticipantThreadPainter несут
  ключ в кортеже, pillRectByKey/prepRectByKey по нему, зоны честным
  collisionZonePath + «!», зона за пределом 6px пересечения спанов не
  создаётся (если не пересекается нарисованными капсулами — не тапается).
  Связки общих задач (participantIds > 1) — ThreadLinksPainter на «шеях»
  пилюль, серым для masked.
- Шторка согласования групповой зоны: заголовки событий зоны
  (_conflictEventTitles по model.id) + «перенос нужно согласовать со
  всеми участниками»; в тестах «Репетиция группы» findsWidgets (шторка +
  карточка канвы), шторку в тестах закрывать Navigator.pop (тап по
  барьеру ненадёжен) с ожиданием фактического закрытия, иначе следующий
  тап уходит в барьер.
- Мета-Row узкой карточки группы (время + бейдж политики): бейдж
  Flexible+FittedBox, иначе overflow 63px на ширине 135px — косметические
  исключения рвут тест с переопределённым FlutterError.onError (байндинг-
  ассерт → вотчдог 10 мин).
- pumpAndSettle на групповых страницах виснет: в тестах только
  ограниченные серии pump; шторку зоны-репетиции искать перебором целей
  по «Разбор записи» (зоны Димы тоже содержат репетицию).
- События на канве дня — СТРОГО по рассматриваемому дню (фикс фидбека
  A15 «пилюли неконтролируемо болтаются»): окно резолвера
  (день−4ч..+28ч) шире суток, `_collectGroupThreads`/иконки пилюль
  фильтруют `_refOnDay`; без фильтра событие соседнего дня получало
  layoutForRange top=0 (клэмп) с реальномасштабной высотой — пилюля
  висела поверх сна и не совпадала ни с карточками, ни с осью.
- Сон в Сжатом — ПОЛНОПРАВНЫЙ блок цепочки упаковщика
  `_packPersonalBlocks` (сон → free → события по времени старта, при
  равных стартах сон раньше): `_SleepZoneBlock` получает
  packedTop/packedHeight (клип старта гэпа к началу дня — тот же, что в
  цепочке). Сон-карточки на сетке (`mapper.yFor`) наезжали на упакованные
  free/события (A15 «Сон 30 мин» поверх «Все свободны»). Регресс-тест —
  по подписям «Сон ·» vs «Все свободны»/«Свободно» (rect inflate 8).
- Осевые моменты Сжатого = ТОЛЬКО границы нарисованных блоков
  (`_drawnBoundaryMoments`: события, free-карточки, блоки сна, края
  дня). Фантомные границы гэпов ПЛАНА, не совпавшие с блоками (план режет
  свободное время иначе, чем freeTimeIntervals: «10:00» при карточке
  «09:30–11:00»), указывали в пустоту; две осевые в 2px («10:00»@210 и
  «11:00»@212) сдвигали пилюльную метку ДО срабатывания дедупа по тексту
  → время задваивалось (порядок обработки axisLabels в pillLabelLayout
  последовательный). Регресс: labels_test «не дублируют текст».
- Равные старты РАЗНЫХ событий (Звонок 15:00–16:20 / Сведение 15:00–16:30)
  дают один keyFor(event,start) — СОБЫТИЯ ключуются range-ключом
  `keyForRange(origin, range)` (старт+конец минуты): layoutOverrides,
  labelsByKey/expandedKeys маппера, капсулы/prep пейнтеров, зоны
  (collision_layout.eventKeyOf), шторка (_conflictEventTitles). Один
  ключ давал: карточка звонка читала раскладку сведения (дыра на канве),
  растяжка пары писала в тот же ключ (пилюля «не по правилу сжатия»),
  зона приписывалась чужой нити, шторка показывала чужие заголовки.
  СОН и free-гэпы остаются на keyFor(start) (равные старты не встречаются).
  Прямая запись overrides[key] = ... вместо putIfAbsent — range-ключ
  уникален, каждый блок хранит свою раскладку, курсор двигается мимо обоих.
  Регрессы: «равные старты — разные раскладки», labels_test.
- Растяжка пилюль/зоны упаковщика — ПЕР-НИТНЫЕ ([stretchGroups]): группа
  на каждого участника = события его нити, КАЖДЫЙ список сортируется по
  времени (участники приходят в порядке schedulables — «соседние по
  списку» ≠ «соседние по времени», без сортировки зонами становились
  ужин↔обед и репетиция↔утро). Пары сквозь участников растягивали пилюли
  на нити без своих зон («пилюли разъединились, карточки расползлись»).
  Личный режим: null = одна группа из всех событий. Группы по ВСЕМ
  участникам — геометрия не зависит от выделенной нити (гоч §8).
- Зоны коллизий нитей группы = зоны ЕДИНОГО пайплайна (Сжатый —
  упаковщик, Шкала — движок), отфильтрованные по нити (зона на нити, если
  ОБА её события там живут, refByKey по range-ключам). Сборка зон из
  нарисованных капсул на экране УДАЛЕНА: при растяжке упаковщиком капсулы
  расходились с карточками, линзы выглядели рвано; prep-коллизии упаковщик
  уже включил в пары растяжки (prep ∩ предыдущее событие) — отдельных
  prep-зон не строить. Упаковщик кладёт свои события зоны, prep-пилюля
  удлиняется до zone.top; групповые prep-капсулы пейнтера несут range-ключ
  события в кортеже (prep, event, color, key).
- Общая задача (participantIds) — КАРТОЧКА на странице КАЖДОГО участника
  (device-фидбек «если это общее событие, то и карточка должна
  отображаться для всех участников»): фильтр карточек группы
  ownerUserId == selectedId || participantIds.contains(selectedId).
  Приватность остаётся: маскировка чужих доменов не трогается (свои
  masked события выбранного остаются masked).
- Линия «сейчас» группы — на ВСЮ канву (_NowLine в внешнем Stack,
  left: 0, withDot, точка-маячок в колонке времени, paintLimit = низ
  контента), а не только в зоне нитей: «красная линия — как на личной».
  УПАКОВАННЫЙ маппинг packedNowY (гоч §8).
- Нить ParticipantThreadPainter._paintMapped — ГЛАДКАЯ: ОДИН прямоугольник
  на весь день (скруглены только торцы), а не RRect на каждый сегмент —
  стыки сегментных капсул читались как «линия разбита на части». Сегменты
  маппера важны только для выравнивания остановок градиента; факт —
  сплошной до «сейчас», ниже — пунктир клипом к тому же контуру.
- Метки времени колонки группы = ТА ЖЕ раскладка pillLabelLayout, что на
  личной (видимость, dy-сдвиг, подавление осевых по тексту): HoursPainter
  группы получает boundaryLabels = не подавленные осевые + метки пилюль,
  hideHourLabelsAt — подавленные часовые «Шкалы». Осевые моменты Сжатого —
  _drawnBoundaryMoments (гоч §8), «00:00» клампится к низу контента.
- Дедуп ось-ось в pillLabelLayout: края растянутых пилюль схлопываются в
  зоне коллизии (осевые 18:45@740 / 19:00@744 в 4px — device-фидбек
  «наложения меток» на группе), и наезда двух ОСЕВЫХ алгоритм не касался.
  Правило: осевая в пороге labelHeight от последней СОХРАНЁННОЙ осевой
  прячется (suppressedAxis) — момент остаётся виден сдвинутой меткой
  пилюли рядом; пилюльная при сдвиге ставится на axis.y ± labelHeight
  (12px зазор допустим по построению). Инвариант «подавленная по тексту
  ось имеет видимую метку пилюли с тем же текстом» — только для
  текст-подавления; ось-ось-скрытые не обязаны её иметь.
- НАБЛЮДЕНИЕ 23 (закрыто, групповой Сжатый Чт «19:00 над 18:45»): корень —
  ПОРЯДОК ПРОХОДОВ в pillLabelLayout, не геометрия. Цепочка упаковщика
  монотонна (ужин [322..378], репетиция [388..444], зазор 10 < labelHeight),
  ось-ось честно прятала «19:00»@388 — но ПОЗЖЕ: старый единый проход при
  обработке оси «18:45» сдвигал пилюльную «19:00» (база 388, в пороге) на
  ближайшую сторону: «вниз»@390 блокировала ещё НЕ подавленная ось
  «19:00»@388 → метка уезжала на 378−12=366, ВЫШЕ оси раннего момента.
  ФИКС (collision_layout.dart, чистая): (1) ось-ось дедуп — ОТДЕЛЬНЫЙ
  первый проход, завершается до развоза меток пилюль; (2) кандидат сдвига
  ТОЛЬКО с хронологически-согласной стороны (база ≥ оси — вниз, база <
  оси — вверх), не «ближайшая». Результат: «19:00»@390 под «18:45»@378.
  ИНВЕРСИИ БАЗ (например «16:20» над «16:00» при ПЕРЕСЕКАЮЩИХСЯ звонке
  15:00–16:20 и закупке 16:00–17:00) — НЕ баг: компактные карточки
  укладываются стопкой, край B (16:00) рисуется ниже края A (16:20) —
  инверсия честно сообщает о пересечении; не «чинить».
- Геометрия группового Сжатого НЕ зависит от выделенной нити (фидбек A15:
  «пилюли должны стоять одинаково при любом выборе линии, отличаться может
  только набор карточек»): единственный зависящий от выделения вход был
  freeSlots упаковщика (free-куски выбранного) — цепочка сдвигала курсор,
  съезжали пилюли всех нитей и ось. Фикс: free-кусы цепочки = свободные
  гэпы ПЛАНА (plan.smartGaps isFree ≥30 мин с клипом к дню — точно те же
  фильтры, что у freeGap-сегментов _makeMapper, chain↔mapper совпадают),
  splitFreeBySyncWindows только для флага зелёной «Все свободны». Серые
  «Свободно» = окна без событий группы вне всех-свободных. Тест: снимок
  layoutForRange капсул + осевых меток до/после debugSetSelectedUser
  (тап по аватару в тестах ненадёжен — добавлен debugSetSelectedUser);
  в снимок брать ТОЛЬКО основной HoursPainter (макс. число boundaryLabels):
  оверлей соседа после свайпа вкладок добавляет свой неполный набор.
- Растяжка пилюль в зоне — ПЕР-НИТНАЯ дважды: (1) группы [stretchGroups]
  по сортированным спискам событий каждой нити (гоч выше), (2) ЗАПИСЬ
  оверрайда — в карту СВОЕЙ нити (`threadPillOverrides` упаковщика,
  ключ = индекс участника): запись растяжки пары в общую `overrides`
  применяла её layoutForRange на ВСЕХ нити (пара «Личное ∩ Репетиция»
  Оли накрывала prep-капсулы Димы и Ля — device-фидбек «скрываются
  prep-пилюли»). КАРТОЧНАЯ геометрия (top/height/prepTop) остаётся
  ОБЩЕЙ — растягиваются только pillTop/pillBottom. Чтение пар в цепочке
  (A-B, B-C одной нити) — `pillTarget[key] ?? overrides[key]!`: нить
  обязана видеть растяжку своей предыдущей пары. Пер-нитный маппер =
  общий packedMapper.layoutOverrides + оверрайды нити (нет своих — null,
  общий packedMapper).
- Prep-капсулы — на ВСЕХ нитях группы (не только выбранного): фильтр
  prepByUser по _selectedUserId убран; prep-кортеж пейнтера — 5 элементов
  (range, prepRange, color, masked, key), masked-капсула серым+штриховка.
  Тогда карточка события стоит на уровне своей prep-пилюли у любого
  выбранного участника (device-фидбек «все prep пилюли отображались
  всегда»).
- Монотонность колонки меток — `monotonicTimeLabels`
  (collision_layout.dart, чистая): инвертированные по Y метки
  («19:30» на срезе разрезанной карточки ВЫШЕ «19:00» — колонка
  читалась «19:00 после 19:30») выбрасываются на ОБЪЕДИНЕНИИ осевых +
  пилюльных; каждому пейнтеру — свой поднабор выживших. Применять
  ТОЛЬКО в Шкале: в Сжатом цепочка упаковщика монотонна по построению,
  dy-сдвиги дедупа легитимны (гейтинг `compressed ? null : ...`;
  применение к Сжатому роняет «метки в хронологическом порядке»).
- Метка «00:00» КОНЦА суток: осевые циклом `h <= 24` (текст `h % 24`),
  y = min(сеточный, threadBottom/dayHeight) — сеточная позиция конца
  суток всегда за paintLimit (device-фидбек «пропала последняя 00:00»).
  КРИТИЧНО: boundary-канал HoursPainter НЕ строить из нарисованных
  границ в Шкале — `drawnBoundaries`/`boundaryMoments` там ПУСТЫ
  (часовые рисует сетка HoursPainter) и колонка оставалась вообще без
  осевых (0 меток, тест «метки Шкалы: 00:00»). В Шкале не подавленные
  осевые = САМ список axisLabels (индекс suppressedAxis совпадает —
  pillLabelLayout получила именно его); в Сжатом — из boundaryMoments
  с УПАКОВАННЫМИ y.
- Тест-гоча демо-данных: единственный БОГАТЫЙ день демо-графа —
  «сегодня» (isToday): спортзал, цепочка коллизий «Обед ∩ Звонок ∩
  Закупка», репетиция с prep-буфером, йога/прогнозы. Якорить
  debugSetViewedDay на СЕГОДНЯ (`DateTime(now.y, now.m, now.d)`):
  якорь «вторник» работал только пока today WAS вторник — в любой
  другой день недели на вторнике остаются 2 события (Фокус-блок, Ужин)
  → 4 пилюльные метки вместо 8 (expect по числу меток падает).
  «Ночь Ани 23:30–07:30» из старого комментария в демо не существует —
  актуальный инвариант проверяет порядок БЕЗ сортировки по минутам.
- Мнимый «рассинхрон колонки часов Шкалы» — это НЕДЕЛЬНЫЙ вид
  (_buildWeekView): там ось ЛИПКАЯ by design (SizedBox timeAxisWidth
  вне скролл-вью, колонки дней скроллятся под ней). На дневном виде
  (Сжатый/Шкала) колонка — слой канвы (HoursPainter) и едет с
  контентом. Отличать по шапке: в Неделе шапка дней сверху и нет дока
  с вкладками; кнопка calendar_view_week_rounded в доке (правый край
  недельного скраббера) переключает Неделю — тап по (994,1995) в
  device-проверках попадал именно в неё.
- На устройстве в Шкалу без пинча: Вс (край недели, смена дня
  невозможна) → тяга ВВЕРХ у нижней границы ≥140px (порог режима
  _modePullThreshold; порог дня 60px сработал бы первым, но на краю
  недели guard его съедает). Пинч через adb недоступен: `input` без
  multitouch, sendevent в /dev/input требует root. Обратный путь в
  Сжатый — тяга ВНИЗ у нижней границы на Вс.
- Пер-нитные цепочки упаковки (П17, фидбек «события разных нитей не
  должны влиять на раскладку карточек друг друга; карточки ближе к
  нитям»): событийная ветка `_packPersonalBlocks` в групповом
  (`isGroup = stretchGroups != null`) ведёт КУРСОР НА НИТЬ:
  `chainOfRef` (model.id → индекс первой нити, общая задача — первая),
  `chainCursors/chainPrevEnds/chainPrevKeys` (+1 solo-цепочка для
  событий вне нитей). Внутри нити всё как раньше: коллайдеры вплотную
  (flushBottom), prep-стопка «А», классическая prep-коллизия П16,
  растяжка пар, зоны. Личный режим не тронут (scalar fallback).
  Карточка = `cardsLeft = threadsWidth − 7` (визуальный край на 6px
  правее края пилюли крайней нити — как на личной). Высота дня:
  `packedBottom = max(chainCursors)`.
  КРИТИЧНОЕ ПРАВИЛО СИММЕТРИИ: события поднимают и `sharedCursor`
  (max), а сон/free — общие блоки — clamp-ят ВСЕ chainCursors и
  сбрасывают prev-состояния. Без подъёма sharedCursor событиями late
  free-карточка (10:00–11:00, 21:30–00:00) вставала на midday-позицию
  поверх утренних блоков, а колонка меток рассыпалась инверсиями
  («10:00»@58 рядом с «07:30»@48, «16:30»@246 над «15:00»@268):
  общие блоки всегда видимы (не привязаны к нити) и обязаны очищать
  место после ВСЕХ цепочек.
  КОЛОНКА МЕТОК при пер-нитных цепочках: разные нити легитимно встают
  на один Y канвы с РАЗНЫМИ моментами (ужин 17:30 Димы и разбор 18:00
  Оли) — жадная `pillLabelVisibility` прятала начало поздней в списке
  (start-vs-start), а ось того же Y прятала ось-ось дедуп, момент
  терялся целиком («18:00 пропала из колонки»). Фикс в
  `pillLabelLayout` (collision_layout.dart) — ТРЕТИЙ проход
  «воскрешение»: спрятанное начало (isEnd НЕ воскрешается) с текстом,
  отличным от всех видимых меток в пороге и от удержанных осевых,
  ставится на свободный Y (dir по моменту от максимального коллайдера,
  до 3×labelHeight); совпадающий текст не воскрешается (текст-дедуп).
  Оба инварианта юнит-тестами в collision_layout_test.dart.
  СЛЕДСТВИЯ для тестов: prep-стопка «серая → prep → красная» с
  карточными зазорами 10px существует ТОЛЬКО когда оба события на
  ОДНОЙ нити-цепочке (на личной канве Димы: разбор∩репетиция);
  репетиция (participantIds Оля+Лёв, owner Дима) упаковывается на
  ПЕРВОЙ нити (владелец), на нити Оли карточной стопки нет — но
  пилюльная растяжка серой на 24px в красную (prep-stæk «А») и зоны
  живут по-прежнему (растяжка пишется в общую карту). Assert'ы
  «зазор = blockGap» на групповой паре разбор∩репетиция заменены на
  «prep-карточка встык к красной + карточка разбора не резервирует».
- Правила пилюль П1–П9 (фидбек пользователя, ФИНАЛЬНЫЕ; реализованы
  в групповом упаковщике `_packPersonalBlocks`, личный канвас не
  тронут, кроме удаления П18-пост-прохода). (П1) Минимум карточки —
  2 строки (56px), prep — 1. КАРТОЧКИ В СЖАТОМ КОМПАКТНЫЕ
  (height = cardH, НЕ natural.height): `heightForRange` для
  пересекающихся/поглощённых событий (равные старты) суммирует куски
  ЧУЖИХ сегментов (122px мусора вместо 56) — «время-истинность»
  несут пилюли, головки и хвосты, НЕ высота карточки. Развёрнутый
  блок (expandedKeys) — единственный честный масштаб. (П2/П3) Верх
  и низ карточки = границы своей пилюли или середина зоны.
  (П5) РАВНЫЕ СТАРТЫ — головки на одном Y: head-проход (isGroup,
  единый контекст по ВСЕМ нитям, entries по старту); при конфликте
  сдвигается ПРЕДЫДУЩАЯ карточка вниз (delta пишет синхронно в
  overrides + threadPillOverrides[c] + курсор её цепочки + shared
  cursor) или текущая едет вниз с поднятием курсора своей. Записи
  range-ключей остаются независимыми — П17 «нити независимы»
  действует для всего остального. (П7) Старт позже — головка строго
  ниже: старт внутри предыдущей карточки — пропорционально времени
  (обобщение формулы П18 на ВСЕ пары нитей), вне — шаг 12px.
  Движение только ВНИЗ. (П6/П7-хвосты) tail-проход ФИНАЛЬНЫЙ, ПОСЛЕ
  pair-прохода растяжек: по событиям, отсортированным по концу;
  target = max(pillBottomY, groupMax равных концов); строго поздний
  конец → низ ≥ lastBottom + 12; растяжки пар не ужимаются (max);
  запись `_withPillBottom` (pillTimeTrue: true) в overrides + карту
  нити. Хвосты ТОЛЬКО в УПАКОВАННЫХ координатах (низ карточки): в
  Сжатом `mapper.yFor(конец)` поглощённого события — позиция чужого
  блока (тот же урок, что 30б «пилюля ужина»); в Шкале низ карточки
  и так время-истинен. (П8) Метка у каждого транзиента, колонка без
  инверсий — при трёх метках в пороге 12px («16:00» ось + «16:20» +
  «16:30» пилюльные) сдвиг-кандидат один (хронологически-согласная
  сторона), занят → лишняя пилюльная метка прячется, дедуп решает.
  (П9) «!» = честное пересечение нарисованных капсул (без изм.).
  ПackedBottom дня учитывает pillBottomY всех overrides. Тесты:
  группа «Правила пилюль П5–П7» (головки/хвосты через
  `state.debugPillLayouts` — ОБЩУЮ карту: порядок пейнтеров НЕ
  гарантирует «first = нить владельца», painter чужой нити читает
  shared-запись соседа); height-тест переписан под компакт-
  реальность Сжатого; П10 «равные старты»: top равны ПО П5, а
  «range-ключи работают» проверяется наличием ОБЕИХ записей по
  ключам keyForRange.
- П19 «раздвижка под карточку в 2 строки» (фидбек пользователя,
  ФИНАЛЬНОЕ правило; ранняя версия со СЖАТИЕМ карточки отменена им же
  на следующий день): при множественной коллизии головка П7 чужой
  цепочки может встать внутрь чужой prep-стопки (низ карточки
  666.4 > верх prep 644 — наезд «Занят · Личное время» на «Дорогу в
  студию»). Карточка НЕ сжимается — остаётся минимальной в 2 строки
  (56px); проход упаковщика (СРАЗУ ПОСЛЕ цепной раскладки/головок,
  ДО pair/tail-проходов) сдвигает ВНИЗ на величину наезда (stretch =
  низ карточки − верх грани) ВСЁ, что ВИДИМО ВМЕСТЕ с ней и лежит
  ниже: записи overrides (+ карты нитей через _shiftLayoutBy — все
  Y-поля), free-карточки, блоки сна; поднимаются chainCursors и
  sharedCursor (packedBottom = max(chainCursors) учитывает раздвижку
  сам). «Видимы вместе» = пересечение «owner ∪ participants» —
  карточки, не видимые ни при одном выбранном, друг друга не двигают.
  Равные головки П5 не двигаются (граница строго ниже top+0.5).
  Фикпойнт (до 8 итераций): раздвижка может открыть новый наезд ниже.
  ПОРЯДОК КРИТИЧЕН: pair/tail считают пилюли, prep-капсулы и зоны
  (стопка «А» 24px-линза, классическая П16) уже на раздвинутой
  геометрии — зонные инварианты «центр = стыку» и «честное пересечение
  капсул» держатся автоматически (старые ассерты «prep встык после
  ужина», «выступ серой ≤24px/12px» заменены: стык S = верх prep =
  низ карточки Оли, серая пилюля до S+12, центр зоны = S). Между
  транзиентами появляется расстояние на высоту растяжки — ПРИНЯТО
  пользователем; «18:45» уходит ниже «18:20» (инверсия времени
  пересекающихся событий — легитимна, не чинить). Карточка в 2 строки
  снова показывает время (showTime height>=44). Регрессы: rect-тест
  «карточка упирается в prep ВПЛОТНУЮ» (+ строка времени),
  prep-стопка-тест (b.top+b.height == r.prepTop), П16-тест по
  debugPillLayouts.
- П19-extend «дорисовка до стыка» (сборка 36 → 37, фидбек: серая
  карточка «Занят · Семейные дела» ОТОРВАЛАСЬ от prep «Дорога в
  студию» — низ карточки стоял на старом стыке, prep уехала на
  растяжку): в П19-проходе карточка, чей низ был ВПРИТЫК к старому
  limit (±0.5px) и сама не сдвигаемая, дорисовывается на stretch
  (height += stretch) через `_withCardHeight` с flushBottom: true
  (без нижнего 3px-маргина — иначе визуальная щель); пишется в
  overrides + карты нитей, chainCursors/sharedCursor поднимаются.
  Повторного срабатывания в фикпойнте нет: после extend
  cardBottom == limit, а visibility-пересечение visByKey защищает
  чужие цепочки (dinner vis {me} ∩ карточка Оли {olya} = ∅).
  СЕМАНТИКА СТЫКА: S = верх prep = низ дорисованной карточки = центр
  зоны; «расстояние растяжки» теперь живёт ВНУТРИ дорисованной
  карточки, зазора между транзиентами нет. Extend НЕ двигает головки
  (П5/П7): head-проход отработал ДО extend, пропорциональность головки
  считается по КОМПАКТНОЙ карточке (56px) — инвариант порядка «строго
  ниже» сохраняется, это не баг. Гоча тестов: assert вида
  «prepTop > ужин.bottom»/«dinnerL.height * frac» после extend
  МЕНЯЕТСЯ на равенство стыка / minCardHeight-формулу; expect-падение
  под overridden onError висит до таймаута и клинит весь файл
  (loading ... [E] «Cannot close sink»).
- Групповые «Все свободны» — ОДИНАРНЫЕ карточки с суммарным
  промежутком (фидбек: пары «13:00–14:00 + 14:00–17:30»): корень —
  plan.smartGaps (meal/rest) резал свободное время на план-куски.
  Теперь общие окна = ДОПОЛНЕНИЕ К ОБЪЕДИНЕНИЮ занятости всех нитей
  (busyByUser: occupiedRange с prep/recovery + сон) ≥30 мин; свободное
  ВРЕМЯ и занятость совпадают с пилюлями/карточками по построению.
  Серые личные куски (свободен выбранному, занят кто-то) из цепи
  УБРАНЫ: они зависели от выделенной нити и ломали инвариант §8
  «геометрия не зависит от выделения» (это показал прогон тестов:
  снимок layoutForRange менялся от debugSetSelectedUser). Заодно
  удалены мёртвые splitFreeBySyncWindows/groupSyncWindows/_subtract
  (семантика «окон синхрона» отменена пользователем).
- «+» на «Все свободны» → нижняя шторка создания ОБЩЕЙ задачи
  (`_showSharedTaskComposer`): название (TextField), FilterChip
  участников домена (domain.participantsIds через resolved.usersById),
  чипы длительности (30 мин/1 ч/2 ч/всё окно, humanDur «1 ч 10 мин»),
  «Создать» disabled при пустом названии/участниках; пишет DomainEvent
  с participantIds в _mockStore + me.children + domain.children +
  ev.parents[domain.id]='Domain' (паттерн rehearsal демо) — событие
  встаёт пилюлями на все нити и карточкой у каждого участника.
  Регресс-хук `debugFreeSlots` (@visibleForTesting) — зеркало freeSlots
  групповой канвы; в тестах pumpAndSettle заменён ограниченными pump.
  Гоча тестов openBandPage: детект групповой страницы — только ФАКТ
  наличия ThreadLinksPainter (любой links.length): в дни без общих
  задач links пуст (Пт демо — репетиция «сегодня»), условие
  links.length >= 2 не срабатывает и свайп «не открывает» страницу.
  Гоча тапов после свайпов: Scrollable держит IgnorePointer(ignoring:
  true) над всем контентом, пока isScrolling (баллистика/снап ещё
  едут) — в fake_async после openBandPage тапы по карточкам МЕРТВЫ
  (tap warns «missed», цепочка hit-test = Column без карточек).
  Лекарство: 12 доп-pump × 500ms после свайпов; «+» выбирать по
  ЭЛЕМЕНТАМ (const-иконка — один инстанс на живую канву И оверлей
  соседнего дня, byWidget даёт «Too many elements»), фильтр — нет
  RenderIgnorePointer.ignoring в ancestry element.renderObject.

- Источник данных таймлайна — TimelineBloc (lib/state/timeline/), НЕ
  мок-стор: bloc собирает граф из Repository (me + children, домены из
  children/domainsIds, участники, TaskList.tasks) и отдаёт
  TimelineState.modelsById; экран наполняет _mockStore в BlocListener.
  Мутации канвы — команды bloc (TimelineEventRescheduled, 
  TimelineSharedTaskCreated); статусные правки — прямое сохранение через
  Repository.saveModels + TimelineInit. Bloc живёт в State экрана
  (initState/dispose): шторки открываются через root navigator ВНЕ
  провайдера — context.read<TimelineBloc> там бросает ProviderNotFound,
  зовут _bloc напрямую. TimelineState несёт revision (монотонный счётчик
  эмиссий): Repository.getModel возвращает КЭШИРОВАННЫЙ инстанс,
  пересборка графа после мутации собирает map из ТЕХ ЖЕ объектов, и
  Equatable-глубокое равенство глушало emit — BlocListener молчал, канва
  не перестраивалась (на Isar работало случайно: там getItem
  десериализует свежий объект; MemoryLocalStorage — тот же инстанс).
  Bloc-тест «мутация применилась» это НЕ ловит: чтение из
  state.modelsById видит мутированный инстанс и без ре-эмиссии.
  Демо-граф (buildDemoGraph) — только тесты:
  FakeRepository сеет его в MemoryLocalStorage, me берётся ИЗ графа
  (пустой User в set me перезаписывает сеяного — все children теряются).
  Первый кадр графа может не существовать: гард «_mockStore.isEmpty →
  пустой каркас» обязателен, иначе resolved.usersById[me]! падает.
  MemoryLocalStorage общий — lib/testing/memory_local_storage.dart
  (seed() синхронен: мутация map до первого await).
  Тест-гоча ленты: тикер animateToPage стартует только со СЛЕДУЮЩЕГО
  кадра — после debugSetViewedDay нужны ДВА pump до поиска ячейки
  соседней недели (один pump ленту не двигает). Бэклог (timeRange null)
  на канве не рисуется (_visibleDayRefs фильтрует), предлагается в
  шторке «Вставить в окно».
- Граф-резоллер читает UI-созданные связи, а не только рукописные:
  задачи списка — из TaskList.tasks (addTask пишет tasks + task.parents,
  но НЕ children; демо-граф ссылал руками), домены — из me.children
  (Model.linkTo не пишет domainsIds). collectBacklog спускается
  домен -> список -> задача. Кандидаты исполнителя задачи на таймлайне —
  me + участники домена САМОЙ задачи, читаются из _mockStore (usersById
  резолвера на личной странице содержит только me). Шторка «Вставить в
  окно» показывает ВСЕ задачи бэклога (гео-фильтр сохранён, вакуумный
  «окно вмещает» убран). Тела карточек «Свободно»/«Все свободны»
  тапабельны (GestureDetector с opaque вокруг Container; вложенный «+»
  выигрывает арену жестов как внутренний распознаватель).
