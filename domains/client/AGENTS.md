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
- Зависший e2e-шаг — не таймаутить джобой: e2e-android дважды висел в шаге
  «Run android emulator e2e tests» по ~50 мин (PR #100/#101, 12.12), джоба
  убивалась общим timeout-minutes: 60 с conclusion=cancelled, шаг upload
  логов (`if: failure()`) не срабатывал — диагностировать нечего, rerun
  вслепую. Здоровый прогон шага 5-6 мин, поэтому у самого шага свой
  `timeout-minutes: 20`: висяк превращается в фейл с залитыми артефактами.
  Общее правило: у тяжёлого шага свой таймаут меньше джобного, upload логов
  тогда доживает.
- Корень того висяка (диагноз от 12.12 по залитым логам): ТЕСТЫ ПРОХОДЯТ
  («✅ Passing tests» на 2-й минуте), но `flutter test integration_test`
  не выходит — teardown харнесса зависает недетерминированно (у #100 тот же
  джоба выходила чисто за 5м16с). Лечится watchdog'ом в
  `run_auth_e2e_tests.sh` (run_android_tests): `timeout 900` вокруг flutter
  test, лог в tee; если процесс убит, а в логе есть «Passing tests» /
  «All tests passed» — считаем успехом. Настоящие падения по-прежнему фейлят.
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
