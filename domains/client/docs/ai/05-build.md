# Сборка, окружение, кодогенерация, тесты, CI

## Установка зависимостей

- Команда: `flutter pub get`, используется в CI с рабочей директорией `./domains/client` — `.github/workflows/dart.yml:38-40`.
- Пакет — `kinnee`, SDK-констрейнт `>=3.13.0 <4.0.0` — `pubspec.yaml:1, 21-22`.

## Запуск в режиме разработки

- Локальная задача запуска в VS Code: конфигурация `"Web debug"` в `.vscode/launch.json:7-15` запускает `program: "lib/main.dart"` на устройстве `-d chrome` с `--dart-define-from-file=.env`.
- Файл `.env` в корне `domains/client` содержит пары `КЛЮЧ=значение` для всех платформ (`CLOSERS_PROJECT_ID`, `CLOSERS_PROJECT_NUMBER`, `CLOSERS_DATABASE_URL`, `CLOSERS_WEB_API_KEY`, `CLOSERS_WEB_APP_ID`, `CLOSERS_WEB_MEASUREMENT_ID`, `CLOSERS_ANDROID_API_KEY`, `CLOSERS_ANDROID_APP_ID`, `CLOSERS_IOS_API_KEY`, `CLOSERS_IOS_APP_ID`, `CLOSERS_MACOS_API_KEY`, `CLOSERS_MACOS_APP_ID`, `CLOSERS_WINDOWS_API_KEY`, `CLOSERS_WINDOWS_MEASUREMENT_ID`, `CLOSERS_WINDOWS_APP_ID`) — `.env:1-21`.
- Эти переменные читаются в коде через `String.fromEnvironment('CLOSERS_...')` в статических полях `DefaultFirebaseOptions.web`/`android`/`ios`/`macos`/`windows` — `lib/firebase_options.dart:43-92`.
- `DefaultFirebaseOptions.currentPlatform` выбирает нужный набор по `kIsWeb`/`defaultTargetPlatform`, для `TargetPlatform.linux` бросает `UnsupportedError` — `lib/firebase_options.dart:18-40`.

## Flavors

- Flavor-конфигурации (Android `productFlavors`, iOS/Xcode schemes с суффиксами) в проекте не найдены: в `android/app/build.gradle` секции `productFlavors` нет, единственная конфигурация — `defaultConfig`/`buildTypes.release` с `applicationId "app.kinnee.mobile"` — `android/app/build.gradle:46-66`.
- `buildTypes.release` подписывается debug-ключом: `signingConfig signingConfigs.debug` — `android/app/build.gradle:60-65`.

## Сборка APK (CI)

- Точная команда из CI:
  ```
  flutter build apk \
    --split-per-abi \
    --dart-define CLOSERS_PROJECT_ID=${{ secrets.CLOSERS_PROJECT_ID }} \
    --dart-define CLOSERS_PROJECT_NUMBER=${{ secrets.CLOSERS_PROJECT_NUMBER }} \
    --dart-define CLOSERS_ANDROID_API_KEY=${{ secrets.CLOSERS_ANDROID_API_KEY }} \
    --dart-define CLOSERS_ANDROID_APP_ID=${{ secrets.CLOSERS_ANDROID_APP_ID }} \
    --dart-define CLOSERS_DATABASE_URL=${{ secrets.CLOSERS_DATABASE_URL }}
  ```
  выполняется с `working-directory: ./domains/client` — `.github/workflows/dart.yml:62-72`.
- Перед сборкой APK CI генерирует `android/app/google-services.json` из секретов через `echo '{"project_info":...}' >> android/app/google-services.json` — `.github/workflows/dart.yml:58-60`.
- Артефакт публикуется шагом `actions/upload-artifact@v4` с `name: 'Kinnee'`, `path: './domains/client/build/app/outputs/flutter-apk/'` — `.github/workflows/dart.yml:199-203`.

## Сборка Web (CI)

- Точная команда из CI:
  ```
  flutter build web --release --base-href /social_mind/ \
    --dart-define CLOSERS_PROJECT_ID=${{ secrets.CLOSERS_PROJECT_ID }} \
    --dart-define CLOSERS_PROJECT_NUMBER=${{ secrets.CLOSERS_PROJECT_NUMBER }} \
    --dart-define CLOSERS_ANDROID_API_KEY=${{ secrets.CLOSERS_ANDROID_API_KEY }} \
    --dart-define CLOSERS_ANDROID_APP_ID=${{ secrets.CLOSERS_ANDROID_APP_ID }} \
    --dart-define CLOSERS_DATABASE_URL=${{ secrets.CLOSERS_DATABASE_URL }}
  ```
  выполняется с `working-directory: ./domains/client` — `.github/workflows/dart.yml:75-83`.
- Публикация на GitHub Pages (домен `web.kinnee.app`) — отдельный самодостаточный
  воркфлоу `.github/workflows/deploy-pages.yml`: при push в main (paths:
  `domains/client/**`) собирает web-бандл заново (base-href "/", `CLOSERS_WEB_*`
  секреты), проверяет `AIzaSy` в бандле, копирует `index.html` → `404.html`
  (SPA-fallback), пакует в артефакт `github-pages` (`upload-artifact@v4` с
  `overwrite: true` — безопасно к перезапускам) и деплоит `deploy-pages@v4`
  с ретраями (3 попытки). Сборка web в dart.yml — только прекоммит-проверка
  секретов, артефакт туда-сюда не передаётся.
- Веб-сборка в CI использует `CLOSERS_WEB_API_KEY`/`CLOSERS_WEB_APP_ID`/`CLOSERS_WEB_MEASUREMENT_ID` (+ `CLOSERS_PROJECT_ID`/`CLOSERS_PROJECT_NUMBER`/`CLOSERS_DATABASE_URL`) — тот же набор, что читает `DefaultFirebaseOptions.web` в `lib/firebase_options.dart`; обе сборки (dart.yml и deploy-pages.yml) проверяют `AIzaSy` в бандле, чтобы пустые секреты роняли джобу, а не выкладывали нерабочее приложение.

## Релизные версии и витрины (шаг 50)

- **Единый источник версии — `tool/release_version.sh`** (bash): `versionName` из git-тэга `vX.Y.Z` на HEAD (тэг = точка выката; без тэга — `<база из pubspec>-dev.<короткий sha>`), `versionCode` — минуты эпохи `floor(unix / 60)`: монотонный без счётчиков и состояния (~30 млн на 12.2026, потолок Google Play 2.1e9 через ~3900 лет), одинаковый на всех трёх витринах. Коллизия возможна только у двух сборок в одну минуту — повторить сборку через минуту. Воспроизводимая сборка: `RELEASE_BUILD_CODE=N`. Режимы: без флага (`NAME=/CODE=`), `--flutter` (`--build-name=X --build-number=Y`), `--flutter --numeric` (только цифры и точки — требование App Store Connect к CFBundleShortVersionString), `--json`. Требует полного fetch (`fetch-depth: 0`), иначе тэг не виден.
- **Все сборки передают флаги версии явно**: CI (dart.yml `build`: APK и AAB — шаг «Resolve release version»), TestFlight (ios-testflight.yml, `--flutter --numeric`, вместо прежнего `run_number`), локально — `make build-apk` / `make build-aab`. Число в pubspec (`1.0.0+1`) — только база dev-versionName; build-номер pubspec больше нигде не используется. AAB-джоба: `flutter build appbundle` в джобе `build` после APK (тёплый Gradle-кеш), артефакт `Kinnee-AAB` (`build/app/outputs/bundle/release/*.aab`).
- **RuStore: черновик бета-версии через Public (S2S) API — `tool/rustore_draft_upload.py`** (python3 stdlib + openssl): токен `POST /public/auth/` (RSA-SHA512 подпись keyId+timestamp; ключ Publish API из RuStore Консоли), `POST /public/v1/application/<pkg>/version` (BETA-черновик; RuStore сам удаляет прежний черновик), загрузка APK (`.../version/<id>/apk?isMainApk=true`). Секреты ТОЛЬКО из env: `RUSTORE_API_TOKEN` либо `RUSTORE_KEY_ID` + `RUSTORE_PRIVATE_KEY_B64`/`RUSTORE_PRIVATE_KEY_FILE`; ключ/токен/подпись не печатаются. `--check-auth` — проверка ключа без мутаций, `--dry-run` — без сети. Локально: `make rustore-draft APK=… [WHATS_NEW=…]`. Ограничения API: нужен ключ Publish API (Инструменты → S2S API; это НЕ push-токен `RUSTORE_SERVICE_TOKEN`), у приложения должна быть активная версия (первый черновик — руками через консоль), файл становится виден в консоли только после отправки на модерацию.
- **Гейт выката** (решение шага 50): зелёный CI + user-scenario прогон на ферме (реестр #155) + чек-лист пользователя (reports/50-release-infra.md). Автоматизацию витрин (Play upload через service account, TestFlight при живом macOS-раннере) включать после первых ручных выкатов.

## Кодогенерация

- Зависимость на генератор объявлена, но команда его запуска (`dart run build_runner build`) не встречается ни в одном файле репозитория: `build_runner: ^2.4.9` — `pubspec.yaml:89` (dev-зависимость), файл `build.yaml` (конфигурация `build_runner`) отсутствует.
- Единственный присутствующий сгенерированный файл — `lib/local_storage/isar/isar_storage.g.dart`, подключён как `part 'isar_storage.g.dart';` в `lib/local_storage/isar/isar_storage.dart:12`.
- Пакет-генератор для Isar (`isar_generator`) закомментирован в зависимостях: `# isar_generator: ^3.1.0` — `pubspec.yaml:85`; активная dev-зависимость `isar_plus_flutter_libs: ^1.2.6` подключает только нативные бинарники, не кодогенерацию — `pubspec.yaml:86`.
- Генератор для Hive также закомментирован: `# hive_generator: ^2.0.1` — `pubspec.yaml:84`, при этом аннотации `@HiveType`/`@HiveField` присутствуют в моделях (`lib/repository/models/models.dart:16-24, 68-93`, `lib/repository/models/user.dart:4, 26, 29`), но соответствующий `.g.dart` для Hive не сгенерирован.
- Заготовки `part`-директив для будущей кодогенерации закомментированы: `// part 'models.g.dart';` — `lib/repository/models/models.dart:14`; `// part 'navigation_stack.g.dart';` — `lib/repository/navigation/navigation_stack.dart:4`.
- Локализация генерируется встроенным механизмом Flutter: `flutter.generate: true` — `pubspec.yaml:132`, плюс включён плагин `flutter_intl.enabled: true` — `pubspec.yaml:133-134`; исходники — `lib/ui/l10n/app_en.arb`, `lib/ui/l10n/app_ru.arb`, сгенерированные файлы — `lib/ui/l10n/app_localizations.dart`, `lib/ui/l10n/app_localizations_en.dart`, `lib/ui/l10n/app_localizations_ru.dart`.
- `firebase_options.dart` генерируется отдельно через FlutterFire CLI, не через `build_runner`: команда `flutterfire configure --project=$project_id` — `firebase_setup.ps1:9`; сам файл помечен `// File generated by FlutterFire CLI.` — `lib/firebase_options.dart:1`.

## Тесты

- Команда: `flutter test`, используется в CI с `working-directory: ./domains/client` — `.github/workflows/dart.yml:54-56`.
- Файлы тестов: `test/repository_test.dart`, `test/models_test.dart`, `test/local_database_test.dart`.
- `test/local_database_test.dart` требует нативный бинарник Isar рядом с тестами: `test/isar_windows_x64.dll` (Windows), `test/libisar_linux_x64.so` (Linux), инициализируется через `Isar.initialize(...)` в `setUpAll` — `test/local_database_test.dart:29-31`; БД закрывают в `tearDownAll` — `test/local_database_test.dart:16-38`.
- Отдельной команды покрытия (`flutter test --coverage`) в CI и `pubspec.yaml` не найдено, при этом в репозитории присутствует файл `coverage/lcov.info` — команда его генерации не найдена.

## Patrol-тесты (шаг 38)

UI-тесты пользовательских сценариев с нативными взаимодействиями (шторка уведомлений, нативные диалоги) — `patrol_test/`; существующие сьюты `integration_test/` не тронуты и продолжают жить как раньше (рекомендация документации Patrol: non-patrol integration tests остаются в `integration_test`).

- Пара версий запинена осознанно (D1): `patrol: 4.12.0` (pubspec.yaml) ↔ `patrol_cli: 4.10.0` (`dart pub global activate patrol_cli 4.10.0`, в CI — шаг `Install patrol_cli` джобы `patrol-test`). Рассинхрон пары роняет сборку тестов (генерируемый `patrol_test/test_bundle.dart` — в .gitignore).
- Нативная часть Android — минимальная (шаг 38, раздел 2): 4 строки в `android/app/build.gradle` (PatrolJUnitRunner, clearPackageData, ANDROIDX_TEST_ORCHESTRATOR, androidTestUtil orchestrator 1.5.1 — только androidTest, публикуемый APK не меняется) + `android/app/src/androidTest/java/app/kinnee/mobile/MainActivityTest.java`. Gradle-плагин Patrol НЕ используется. `testBuildType release` и `releaseImplementation project(":patrol")` сознательно НЕ добавлены (утащили бы Patrol в публикуемый APK; release-режим Patrol на Android не нужен).
- **POST_NOTIFICATIONS**: `patrol test` переустанавливает пакет (права сбрасываются), orchestrator с `clearPackageData` делает `pm clear` перед КАЖДЫМ тестом, а живой диалог разрешений пересоздаёт MainActivity и убивает изолят с тестовым изолятом (гонка 16.12). Поэтому `MainActivityTest` выдает право через `UiAutomation.grantRuntimePermission` ВНУТРИ `runDartTest` (после per-test очистки, до запуска Dart-тела) и **целевому пакету** — `getTargetContext().getPackageName()`: `getContext()` возвращает пакет тестов `app.kinnee.mobile.test`, грант молча уходит в него. Грант из `@Parameters` или adb до прогона не работает. Дополнительно продукт запрашивает право только при `areNotificationsEnabled() == false`: повторный request под свежим грантом замирал навсегда (колбэк диалога не приходит).
- Сценарий: `patrol_test/smoke_test.dart` — знакомство (QR + ввод payload руками) → общий домен → список задач → задача с исполнителем → локальное уведомление (P0: `PushNotificationService.showEvent` с payload из `encodePushDataPayload` — тем же, что кладёт релей в data FCM; БЕЗ релея/FCM) → тап по системному уведомлению (`openNotifications` + `tapOnNotificationBySelector`) → диплинк `/tasklist/<id>?highlightTaskId=` → пульс-подсветка тайла (шаг 36). Пара свежих prod-аккаунтов на каждый прогон (`Uuid`-суффикс), бэкенд — прод `closers-cd24f` (дефолтные настройки нового пользователя).
- Второй сценарий: `patrol_test/domain_timeline_visibility_test.dart` (тег `domain-timeline`, вне CI-джобы) — каноническая видимость таймлайна и слияние учёток на паре fresh-аккаунтов: вид домена показывает обе задачи каждому полной карточкой (пилюли читаются из `ParticipantThreadPainter.capsules` по ключу нити `UiKeys.timelineThread`), личный таймлайн прячет чужие, копия «Занят» партнёра — маскированная капсула без названия, после «Попробовать» → «Войти существующим» с переключателем слияния дело временного пользователя остаётся на личном таймлайне вошедшего. Соседние страницы пейджера смонтированы — тексты/пейнтеры фильтруются по текущей странице (как в `test/timeline/*`). Чип исполнителя в шторке деталей ищется по `UiKeys.taskExecutorChip(userId)` — у «я» подпись чипа локализованная («Мне»), а не имя. Время задач для таймлайна считается от «сегодня» в момент создания задач, а не в начале теста, и ожидание карточек/нитей — опросом (график строится блоком не в первом кадре): прогон через полночь с датой от старта теста оставлял задачи «вчера» и показывал пустой «Сегодня». Поле заголовка новой задачи — `find.descendant(of: find.byKey(ValueKey(taskId)), matching: find.byType(TextField))`: когда в списке уже есть задачи, первый `TextField` страницы принадлежит чужому тайлу, и «вторая» задача молча переименовывала первую (диагностика 29.12: одна и та же задача в дампе дважды, исполнитель и время — от второй).
- Запуск: `tool/run_patrol_smoke.sh` (сам грузит эмулятор `closers-patrol`, android-34 google_apis x86_64, либо `-s <serial>` на устройство фермы; CLOSERS_* dart-defines обязательны — прод). Makefile: `make patrol-smoke`, `make patrol-smoke-debug`. Иной сценарий: `PATROL_TARGET=patrol_test/<file>.dart tool/run_patrol_smoke.sh -s <serial>`. CI: джоба `patrol-test` в `dart.yml` (прекоммит, эмулятор, тот же Gradle-кеш, что у e2e-android).
- Селекторы — только `Key` из `lib/ui/keys.dart` (единый источник имён, D5); текст используется только для содержимого, которое придумывает сам тест (имена/заголовки с UUID-суффиксом) и для системного UI (текст уведомления). `$$` в Patrol 4.x нет; списки — `$(...).at(i)`.
- Грабли: `pumpAndSettle` не завершается на сплэше (Lottie) и на пульсе подсветки — использовать `$.pump(...)` и `waitUntilVisible`; таймауты сетевых ожиданий — большие (синк ~5 с цикл, регистрация аккаунтов до минуты); `--tags`/`--exclude-tags` с выражениями (`patrol test --tags smoke`), теги объявляются параметром `tags:` у `patrolTest`. Параллельные Gradle-сборки запрещены — patrol test сам зовёт Gradle.
- Ещё грабли Patrol (переехало из AGENTS.md §3): `enterText` по умолчанию снимает фокус
  (`hideKeyboard: true`) — для полей с сабмитом по IME action вводить с
  `hideKeyboard: false`, иначе `receiveAction` молча отбрасывается (PatrolBinding
  не регистрирует testTextInput); задачи списка — в карте `TaskList.tasks` (не
  children); чип исполнителя в шторке строится из MemberProfile партнёра — она
  появляется только после его входа в домен; карточка ниже первого экрана ListView
  не hit-testable — `scrollTo()` перед тапом.
- **Клин SwiftShader на кадре таймлайна** (30.12.2026, visibility #195, шаг 128 — тап вкладки таймлайна после relogin): Impeller (OpenGLES) поверх SwiftShader-эмулятора клинит qemu-процесс ХОСТА — logcat гостя замолкает целиком (системные процессы тоже), dart-результат теряется («Successful: 0 / Failed: 0» + финализатор `AdbTimeout: package service not ready`), при kill — segfault эмулятора. История: ~50% попыток с появления сценария (#202, 28.12), с вечера 29.12 — почти 100%; краснели и докс-PR, на том же дереве бывали зелёные прогоны, ферма (AYYA/A15) стабильно зелёная — среда рендер-стека CI, не код. Фикс — `android/app/src/debug/AndroidManifest.xml`: `io.flutter.embedding.android.EnableImpeller=false` — тестовые сборки (patrol-test, e2e-android, локальный `flutter run`) рендерят через Skia/GLES (доимпеллерный путь); release/profile не затронуты. Диагностика красного patrol-test: сначала грепать логкат артефакта — если тишина ТОТАЛЬНАЯ (обрыв в момент шага, без Fatal signal), это клин среды, rerun оправдан, свою ветку не винить.
- На arm64-хостах (macOS Apple Silicon) дефолтный образ `x86_64` QEMU отвергает (`Avd's CPU Architecture 'x86_64' is not supported ... on aarch64 host`) — задавать `ANDROID_SYSTEM_IMAGE=system-images;android-34;google_apis;arm64-v8a`; скрипт не пересоздаёт существующий AVD под другой образ — перед сменой удалить `~/.android/avd/closers-patrol*`.
- iOS (таргет `RunnerUITests`, `--release`, подпись) — ОТЛОЖЕН отдельным шагом (решение №1: Android сначала).

## Анализ кода

- Конфигурация анализатора: `analysis_options.yaml:10` — `include: package:flutter_lints/flutter.yaml`; правило `unnecessary_library_name: false` переопределено — `analysis_options.yaml:26`.
- Шаг `flutter analyze` в CI присутствует, но закомментирован: `#- name: Analyze project source` / `#  run: flutter analyze` — `.github/workflows/dart.yml:46-49`.
- Шаг `dart format --output=none --set-exit-if-changed .` в CI также закомментирован — `.github/workflows/dart.yml:42-44`.

## CI: полный пайплайн

- Файл: `.github/workflows/dart.yml` (в корне репозитория `social_mind`, не в `domains/client`), имя воркфлоу — `Kinnee Flutter` — `.github/workflows/dart.yml:6`.
- Триггеры: `push`/`pull_request` в ветку `main` с фильтром `paths: [ "domains/client/**" ]`, а также `workflow_dispatch` — `.github/workflows/dart.yml:8-15`.
- Джоба `build` выполняется на `ubuntu-latest` с правами `contents: write`, `pages: write`, `id-token: write` — `.github/workflows/dart.yml:18-23`.
- Шаги по порядку: `actions/checkout@v4` → `actions/setup-java@v2` с `distribution: "temurin"`, `java-version: '17'` → `subosito/flutter-action@v2` (пин 3.50.2) → `flutter pub get` → `flutter test` → генерация `google-services.json` → `flutter build apk --split-per-abi ...` → `flutter build web --release` (base-href "/") + проверка `AIzaSy` в бандле → `actions/upload-artifact@v4` (APK-артефакт `Kinnee`). Публикации Pages здесь нет — деплой в отдельном `deploy-pages.yml` (см. выше).

## Разовая настройка Firebase/FlutterFire (локально)

- Скрипт `firebase_setup.ps1` выполняет по порядку: `npm install -g firebase-tools`, `npm i -g firebase`, `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`, `$env:NODE_TLS_REJECT_UNAUTHORIZED=0`, добавление `Pub\Cache\bin` в `$env:Path`, `dart pub global activate firebase`, `firebase login --reauth`, `dart pub global activate flutterfire_cli`, `flutterfire configure --project=$project_id`, `flutter pub add firebase_core` — `firebase_setup.ps1:1-10`.

## Подъём версии контракта хранилища (замок схемы, шаг 10)

`kStorageProtocolVersion` (`lib/repository/repository/storage_schema.dart`) поднимается
ТОЛЬКО при ломающем изменении контракта RTDB (пути, конверт записи, протокол
реестров, несовместимые ужесточения правил). Подъём — деплой-акт, порядок строгий:

1. **Правила** (`database/database.rules.json`): поднять потолок в `.write` узла
   `schema` (`newData.child('version').val() <= N`). Статический инвариант
   (`test/firebase_rules_test.dart`) сверяет потолок с `kStorageProtocolVersion` —
   один PR обязан нести оба изменения, иначе тест красный.
2. Матрица (`tool/check_rules_backward_compatibility.py`): сценарий
   `schema_upgrade_*` под новую версию с `expect='allow'`; прогнать
   `python3 tool/check_rules_backward_compatibility.py --base origin/main`
   и эмуляторный тест перед деплоем.
3. **Деплой правил** (мерж в `main` = джоба `deploy-rules`) — ДО выката сборок:
   клиенты со старым потолком маркер поднять не смогут, но новые сборки читают
   маркер раньше записи и останавливаются баннером, если хранилище «слишком
   новое» — обратный порядок (релиз раньше правил) отрезал бы синк всем.
4. **Ферма/выкат** сборок с новым `kStorageProtocolVersion`: клиент лениво
   поднимет маркер до N при первом цикле; старые сборки (о маркере знающие)
   останавливаются баннером «хранилище обновлено новой версией» и уезжают сами
   после обновления — их очередь никто не чистил.

Сброс застрявшего/ошибочно поднятого маркера — только через консоль Firebase
или Admin SDK (даунгрейд и удаление правилами запрещены). Серверная проверка
версии (кворум, владелец) — за Cloud Function, вне v1.

Деплой правил вообще (не только при подъёме версии) — мерж в `main` = джоба
`deploy-rules`; откат — revert мержа. Шаг 22 («конверт без типов», мерж PR
`feat/rules-type-agnostic`) — ПОСЛЕДНИЙ деплой правил «из-за типа»: таблица
пар ушла из правил, дальше новый тип модели деплоя не требует вовсе
(только клиент: манифест + фабрика + фикстура). Шаг 16 (первый новый тип,
RawThought) начинается только после мержа шага 22: клиент с новым типом при
старых (таблица пар) правилах получал бы `permission-denied` и откат правок.
После перехода порядок «тип раньше правил» невозможен по определению — правил
типы больше не касаются. После каждого деплоя правил — минимальная ферма-
проверка: логин + создание задачи на двух устройствах. Caveat: после релиза
шага 16 (клиент с новым типом) откат правил на «до-22» ломает такие клиенты —
`permission-denied` и откат правок; revert деплоя правил после шага 16 —
только вместе с откатом релиза.

## Эмуляторы

### Firebase Local Emulator Suite (Auth + Realtime Database)

- Запуск эмуляторов: `firebase emulators:start --only auth,database --project closers-test` (порты по умолчанию: Auth — 9099, RTDB — 9000).
- Интеграционные тесты против эмуляторов лежат в `test/integration/` (`firebase_emulator_test.dart`, `collaboration_emulator_test.dart`); запускаются только на web-платформе и пропускаются без `--dart-define=RUN_EMULATOR_TESTS=true`.
- Полный запуск (сsanitize правил RTDB, старт эмуляторов, заливка правил, тесты): `make test-emulator` или `tool/run_firebase_emulator_tests.sh`.
- Тесты подключаются к эмулятору через `useAuthEmulator(emulatorHost, authPort)` и `useDatabaseEmulator(emulatorHost, dbPort)` — константы из dart-define `EMULATOR_*` (умолчания — порты по умолчанию харнесса).
- Порты и проект эмуляторов настраиваются окружением через `tool/emulator_env.sh` (его source'ят харнесс-скрипты): `EMULATOR_PROJECT`, `EMULATOR_AUTH_PORT`, `EMULATOR_DB_PORT`, `EMULATOR_HUB_PORT`, `EMULATOR_FUNCTIONS_PORT`, `EMULATOR_LOGGING_PORT` (порт logging-эмулятора CLI — без него два одновременных CLI крашатся на bind захардкоженного 4500), `EMULATOR_HOST` (хост из тестов), `EMULATOR_REST_HOST` (хост для curl/REST). Умолчания харнесса: проект `closers-test`, Auth 9099, DB 9000, Hub 4400, Functions 5001; `EMULATOR_PORT_OFFSET=N` прибавляется ко всем портам — так расходятся параллельные сеансы на одной машине (каталог харнесса `EMULATOR_DIR` при этом получает суффикс `-N` (например, `firebase_emulator-20`), чтобы сеансы не переписывали firebase.json друг друга).
- Скрипты ждут СВОЙ эмулятор (`wait_for_own_emulator` в `tool/emulator_env.sh`): если процесс эмулятора умер или не ответил за таймаут, прогон падает сразу — без заливки правил, чистки базы и запуска тестов (иначе при занятых портах правила уезжали в чужой эмулятор, а его база стиралась). Перед стартом своего firebase порты проверяются на занятость (`assert_emulator_ports_free`): занятые порты — падение сразу с подсказкой про `EMULATOR_PORT_OFFSET`.
- Эмуляторы для тестов гасятся только по PID своего процесса (trap `kill`); `pkill -f` запрещён — он убивает эмуляторы других сеансов.

### Грабли харнесса эмулятора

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
  (`Model.linkTo` сохраняет через синглтон).
- Web-раннеры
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

### Supabase (локальный стек)

- Запуск: `supabase start` — приложение подключается к `http://127.0.0.1:54321` с локальным anon-ключом (см. `supabase/README.md`).
- Накат миграций (`supabase/migrations/`): `make supabase-migrate` (= `supabase db reset`).

### Правила удаленных хранилищ

- Правила RTDB: `database/database.rules.json` (Firebase-конвенция для RTDB rules). Модель доступа (какой путь кому открыт) — `docs/ai/17-rtdb-rules.md`, «Правила доступа RTDB».
- Проверка перед мержем/деплоем:
  - `python3 tool/check_rules_backward_compatibility.py --base origin/main` — матрица доступа на эмуляторе (нужны `firebase-tools` 15.x и `JAVA_HOME` с JDK 21+; в CI версия пиннится — `FIREBASE_TOOLS_VERSION` в `.github/workflows/dart.yml`, 16.x требует JDK 25): операции с актёрами u1/u2/u4/u5/u3/bad/anon, ожидания `allow`/`deny` (`expect='deny'` — намеренное ужесточение, `expect='allow'` — явное разрешение), плюс цепочка реальных записей клиента без ожиданий (обратная совместимость: разрешённое старыми правилами не должно сломаться); джоба CI `firebase-rules-compat` — матрица и эмуляторные сьюты.
  - `bash tool/run_emulator_tests.sh` — интеграционные сьюты живым SDK (web/chrome): транспорт, два пользователя, `test/integration/rules_access_emulator_test.dart`; базу между сьютами чистит харнесс (REST с токеном владельца).
  - `flutter test test/firebase_rules_test.dart` — статические инварианты файла правил.
- Деплой RTDB: автоматически при push в `main` (джоба `deploy-rules` после `firebase-rules-compat`, `tool/deploy_firebase_rules.py` с сервис-аккаунтом из секретов); вручную — тот же скрипт с `CLOSERS_FIREBASE_SERVICE_ACCOUNT_JSON`. Откат — revert мержа в `main`.
- Правила Cloud Firestore: `firestore/firestore.rules` (пока пермиссивные для аутентифицированных, с TODO на per-user). Деплой: `firebase deploy --only firestore:rules`.

### Запуск интеграционных тестов

- `make test-emulator` — стартует эмуляторы в фоне (если не запущены) и запускает `flutter test --platform chrome test/integration --dart-define=RUN_EMULATOR_TESTS=true`.
- Обычные юнит-тесты (`flutter test`) интеграционные тесты на эмуляторах не запускают.

### Web-e2e вручную (playwright-core)

Сборка: `flutter build web --release --base-href /social_mind/ --dart-define ...` (флаги —
в memory «Прод-Firebase e2e рецепт»). Локальная раздача с base href: каталог
`build/webroot/social_mind` — симлинк на `build/web`, сервер из `build/webroot`.
Драйвер: playwright-core (`npm i playwright-core --no-save` в `/tmp/web-e2e`),
`chromium.launch({channel: 'chrome'})`, клики по координатам bounding box
семантических узлов (`flt-semantics`, включаются кликом по `flt-semantics-placeholder`;
CanvasKit-текст в DOM не попадает). IconButton в семантике без подписи — искать по
позиции/размеру. Крашдерево: `[pageerror] DartError: ...` в консоли playwright.
Так же работает и против прод-Pages (URL `https://prigodaoleg.github.io/social_mind/`).

## CI/мерж и пуш-инфраструктура: детали

### iOS-джобы CI отключены (macOS-раннеры не выдаются)
- 17.12.2026 GitHub перестал выдавать macOS-раннеры: джобы `build-ios` и `e2e-ios-simulator` в `.github/workflows/dart.yml` висели 15 минут и падали «not acquired by Runner» (PR #120). Обе джобы отключены через `if: false` — в PR они видны как skipped и раннер не запрашивают. Определения джоб сохранены: после настройки self-hosted раннера на нашей машине вернуть им `runs-on: [self-hosted, macOS]` и убрать `if: false` (пропущенные прогоны добиваются `gh run rerun --failed`).
- Локальная замена `build-ios` (macOS, из `domains/client`): `flutter test` (сначала скопировать нативную Isar-библиотеку: `cp "$(find "$HOME/.pub-cache" -path '*isar_plus_flutter_libs*/macos/libisar.dylib' | head -n 1)" test/libisar_macos.dylib`), затем `tool/run_firebase_emulator_tests.sh`, затем `flutter build ios --release --no-codesign --dart-define ...` (флаги `CLOSERS_*` — из `.env`/`--dart-define-from-file`).
- Локальная замена `e2e-ios-simulator`: `make test-auth-e2e-ios` (= `tool/run_auth_e2e_tests.sh --platform ios`), отладочно — `make test-auth-e2e-ios-debug` (= тот же скрипт с `--debug`, как было в CI).
- `ios-testflight.yml` тоже на `macos-latest`, но запускается только вручную/по push в `release/testflight`, PR не блокирует — оставлен как есть до перевода на self-hosted.

### Gradle-джобы и Maven-троттлинг
- Maven Central троттлит GitHub Actions-раннеры (HTTP 429 на kotlin-*.pom). Тяжёлые Gradle-джобы (e2e-android и т.п.) требуют прогрева кеша Gradle (`flutter build apk --debug` с ретраями) и кеширования `~/.gradle` между запусками — шаги «Warm up Gradle dependencies» и «Cache Gradle» в `.github/workflows/dart.yml`.
- Кеш скоупится по ветке: на push в main тяжёлые джобы не запускаются, поэтому main-скоупед кеша нет, и каждая новая PR-ветка начинает с холодной загрузки — при длинной волне 429 первая джоба ветки падает (e2e-android в PR #123, 19.12: 6 ретраев за ~20 мин волну не пережили). Лечение — `.github/workflows/cache-keeper.yml`: ежедневный cron + workflow_dispatch на main, `flutter build apk --debug` с теми же ретраями, ключ кеша побайтово совпадает с dart.yml (иначе PR-ветки его не найдут). Кеш default-ветки виден всем веткам — холодный старт исчезает. Если ключи расходятся после правки dart.yml — синхронизировать keeper.
- Параллельные Gradle-сборки локально запрещены — дерутся за `build/`, собирать последовательно.

### Зависший e2e-шаг (watchdog)
- Зависший e2e-шаг — не таймаутить джобой: e2e-android дважды висел в шаге «Run android emulator e2e tests» по ~50 мин (PR #100/#101, 12.12), джоба убивалась общим `timeout-minutes: 60` с conclusion=cancelled, шаг upload логов (`if: failure()`) не срабатывал — диагностировать нечего, rerun вслепую. Здоровый прогон шага 5–6 мин, поэтому у самого шага свой `timeout-minutes: 20`: висяк превращается в фейл с залитыми артефактами. Общее правило: у тяжёлого шага свой таймаут меньше джобного — upload логов тогда доживает.
- Корень того висяка (диагноз 12.12 по залитым логам): ТЕСТЫ ПРОХОДЯТ («✅ Passing tests» на 2-й минуте), но `flutter test integration_test` не выходит — teardown харнесса зависает недетерминированно (у #100 та же джоба выходила чисто за 5м16с). Лечится watchdog'ом в `run_auth_e2e_tests.sh` (run_android_tests): `timeout 900` вокруг flutter test, лог в tee; если процесс убит, но тесты напечатали результаты — успех только при отсутствии провалов (`Some tests failed`, `+N -M:`, «N tests passed, M failed»). Раньше условие «Passing tests» маскировало и реальные падения: create_buttons падал на main с 6dc2de7 (устаревший `Icons.add_circle`), а джоба оставалась зелёной.
- Зависание запуска (PR #111, 15.12: четыре прогона подряд «0 tests passed» — APK установился, 14 минут тишины, exit 124; локально тот же скрипт на том же коммите проходит): в артефакте был только лог QEMU. Теперь `run_android_tests` чистит logcat на попытку и держит watchdog старта (`E2E_STARTUP_TIMEOUT`, 240 с): нет строк «NN:NN +K» — собирает диагностику «в моменте» (logcat, фокус окна, пакет приложения, скриншот → `.dart_tool/android_e2e_startup_hang_attemptN_*`), убивает прогон и делает вторую попытку. После каждой попытки те же файлы сохраняются как `.dart_tool/android_e2e_attemptN_*`; шаг «Upload e2e logs» в dart.yml заливает их всегда (`if: always()`) — диагностика нужна и при зелёном ретрае.

### Гонка POST_NOTIFICATIONS в e2e-android (диагностика 16.12)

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

### Мерж и ветки
- CI зелёный ≠ «мержится»: branch protection может требовать approving review (автор сам себе апрув оставить не может). Мерж с `--admin` или ожидание ревью — согласуется с пользователем.
- Ветка для PR отходит от свежего `origin/main` (сначала `git fetch` + проверка `merge-base`): воркфлоу по заданию пользователя может стоять в корне монорепо, а локальный HEAD содержать чужую незакоммиченную в main работу — иначе в PR уедут чужие коммиты (кейс PR #85, починено ребейзом).

### Cloudflare Pages и зона kinnee.app
- `wrangler pages deploy`: проект НЕ создаётся автоматически — первый деплой падает с `Project not found [8000007]`. Перед деплоем нужен идемпотентный шаг `pages project create <имя> --production-branch=main` с `continue-on-error: true` (`.github/workflows/deploy-landing.yml`). Секреты: `CLOUDFLARE_API_TOKEN` (Pages: Edit) + `CLOUDFLARE_ACCOUNT_ID`.
- HTTP/3 (QUIC) зоны kinnee.app выключен СПЕЦИАЛЬНО: часть сетей РФ блокирует UDP 443, браузерный кэш alt-svc (до суток) продолжает вести клиентов по h3-маршруту, и сайт «висит» даже после выключения. Не включать без проверки из РФ-сетей; ECH тоже выключен (диагностика 05.12, web.kinnee.app).
- Деплой web.kinnee.app — `deploy-pages.yml`, самодостаточный: сборка web-бандла при push в main и деплой в одном ране (custom domain GitHub Pages; сети РФ рвут крупные ответы Cloudflare, поэтому Pages/Fastly, лендинг kinnee.app — на Cloudflare). НЕ возвращаться к cross-run схеме «артефакт из PR + re-upload»: race «CI завершился до Merge» (деплой навсегда скипался, кейс 05.12) и дубликаты артефакта при rerun («Multiple artifacts named github-pages», кейс 06.12). В текущей схеме перезапуск безопасен (`overwrite: true`), транзиентные фейлы ретраятся в том же ране (3 попытки).

### iOS TestFlight
- Публикуется ОСОЗНАННО, не на каждый мерж в main (решение 11.12): `ios-testflight.yml` срабатывает только на push в `release/testflight` или ручной dispatch (ветка в UI — должна содержать файл воркфлоу, т.е. браться от свежего main). Публикация готовой фичи: мерж `main -> release/testflight` или dispatch.
- Секреты: `APPSTORE_ISSUER_ID` / `APPSTORE_KEY_ID` / `APPSTORE_P8_BASE64` + `CLOSERS_IOS_*`; подпись облачная (API key, роль «Администратор» — «Менеджер приложения» не может создать distribution-сертификат), `-allowProvisioningUpdates`; заливка — fastlane pilot (`ios/fastlane/Fastfile`, каталог именно fastlane).
- Краш iOS-приложения на устройстве: смотри `build_version` в `.ips` — релизные сборки
  (make build-ipa, CI, TestFlight) получают номер из `tool/release_version.sh` (минуты эпохи),
  сборки БЕЗ флагов версии (`flutter run`, `make ios`) — из pubspec (1.0.0+1 → «1»). Так
  различают, ЧЕЙ билд упал.
- Debug-сборка Xcode 16+ НЕ запускается с иконки (без отладчика): Swift-код вынесен в `Runner.debug.dylib`, краш `swift_getObjectType` в `GeneratedPluginRegistrant` (кейс 12.12). На устройство «для пользования» — только Release (`flutter build ios --release` + ios-deploy) или TestFlight; debug — только под flutter run/attach.

### Пуши (foreground-семантика по платформам)
- iOS: foreground-показ делает сам firebase_messaging — `setForegroundNotificationPresentationOptions(alert/badge/sound: true)` (по умолчанию все false — пуши при открытом приложении молча не показываются). Локальный show из `onMessage` НЕ помогает (firebase_messaging перехватывает delegate UNUserNotificationCenter); локальный показ оставлен только для data-only сообщений.
- Android: наоборот, firebase_messaging в форграунде НЕ показывает notification-пуши — показ локально через `flutter_local_notifications` в `onMessage`, иначе пуш теряется (кейс 12.12, POCO HyperOS / P20 EMUI).
- RuStore Push Kit (устройства без GMS): провайдеры — реестр `PushProvider` в `lib/notifications/` (gms = FCM, rustore = RuStore; токены в RTDB `push_tokens/<uid>/<deviceId>` с полем `provider`, отправитель выбирает канал по нему; записи без поля = gms). rustore включается только `--dart-define=RUSTORE_PROJECT_ID` (без него пустой project_id в манифесте безопасен). S2S-отправка — GH-секрет `RUSTORE_SERVICE_TOKEN`, POST `https://vkpns.rustore.ru/v1/projects/<ID>/messages:send`. Грабли сборки: pushclient 7.6.0 тянет androidx.work 2.7.1 → краш «Failed to create an instance of androidx.work.impl.WorkDatabase»; лечится work-runtime-ktx 2.11.2 в `android/app/build.gradle` + keep-правило `-keep class androidx.work.impl.WorkDatabase_Impl { <init>(); }` в `proguard-rules.pro` (R8 full mode срезает no-arg конструктор). Foreground-семантика RuStore — как iOS: notification-пуш SDK показывает САМ, локальный show даст дубль; развалка — `PushMessage.displayedByProvider`. Условия канала: RuStore установлен/поддерживает пуши/авторизован + фон разрешен; подпись APK должна совпадать с SHA-256 в консоли RuStore. Плагин flutter_rustore_push — из nexus `nexus-external.vkteam.ru`; JVM-конфликт (1.8 vs 21) решен хуком KotlinCompile в корневом `android/build.gradle`.

### Офлайн-первый логин
- Hashed_password (выведен из секрета) персистится ДО `createUserAndAuth` (сеть могла упасть), а `authRemoteStorages` при `user-not-found` создает учетку тем же паролем — иначе пользователь, созданный офлайн, навсегда остается без аутентификации RTDB: строгие правила БД режут и синк, и запись push_tokens (кейс 12.12, P20: логин при выключенном Wi-Fi).
