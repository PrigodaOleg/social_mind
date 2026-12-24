# Шаг 49 (кодовый шаг 38) — Интеграция Patrol + первый smoke-сценарий (Android)

Статус: **реализовано, PR [#171](https://github.com/PrigodaOleg/social_mind/pull/171)** (`feat/patrol-setup` от свежего `origin/main` = `e2ab23e`; не мержить до согласования). iOS — отложен отдельным шагом (решение №1: Android сначала). Дизайн и проверенная совместимость Patrol 4.x — `reports/38-patrol-design.md` (киnee-roadmap), грабли — `docs/ai/05-build.md`, «Patrol-тесты».

## Что сделано (по решениям пользователя из раздела 8/9 дизайна)

| Решение | Как выполнено |
|---|---|
| №1 Android сначала, iOS затем; пофайловый дифф-список с объяснением | Полный список — в описании PR #171 и ниже; в этом PR iOS не тронут |
| №2 устройства фермы любые | `tool/run_patrol_smoke.sh -s <serial>`; `patrol test` сам делает uninstall до/после (данные стираются) |
| №3 бэкенд первого сценария — прод со свежими аккаунтами | Пара `PatrolA/B-<uuid12>` на каждый прогон; дефолтные настройки нового пользователя смотрят в `closers-cd24f` |
| №4 каталог тестов `patrol_test/` | Умолчание Patrol 4.x; non-patrol сьюты остались в `integration_test/` (D2) |
| №5 CI-джоба сразу | Джоба `patrol-test` в `dart.yml`: эмулятор android-34, прод-конфиг, общий Gradle-кеш с e2e-android |
| №6 живой пуш гейтит первый сценарий (без пуш-гейта или с моком) | Сценарий — уровень P0: локальное уведомление тем же API, что реальный пуш (`PushNotificationService.showEvent` + payload из `encodePushDataPayload` — то же, что релей кладёт в FCM data), БЕЗ релея/FCM; в CI только тег `smoke`, гейт живого пуша — на ферме (раздел 9 дизайна) |

## Пофайловый дифф-список

### Нативные правки Android (2 файла; публикуемый APK не меняется)

| Файл | Правка | Почему |
|---|---|---|
| `android/app/build.gradle` | +4 строки: `testInstrumentationRunner "pl.leancode.patrol.PatrolJUnitRunner"`, `testInstrumentationRunnerArguments clearPackageData: "true"`, `testOptions { execution "ANDROIDX_TEST_ORCHESTRATOR" }`, `androidTestUtil "androidx.test:orchestrator:1.5.1"` | только androidTest-инфраструктура («Old Android setup (Groovy)»); Gradle-плагин Patrol не нужен; `testBuildType release` и `releaseImplementation project(":patrol")` сознательно НЕ добавлены — иначе Patrol попал бы в публикуемый APK (D3) |
| `android/app/src/androidTest/java/app/kinnee/mobile/MainActivityTest.java` | новый (~50 строк из документации + grant POST_NOTIFICATIONS через `UiAutomation.grantRuntimePermission`) | grant ДО старта Dart-теста: `patrol test` переустанавливает пакет (adb-grant до прогона стирается), а живой диалог разрешений пересоздаёт `MainActivity` и убивает FlutterEngine с тестовым изолятом (гонка 16.12, AGENTS.md) |

`macos/Flutter/GeneratedPluginRegistrant.swift` обновлён автоматически `flutter pub get` (patrol регистрируется и из dev-зависимостей — тот же паттерн, что `integration_test`); на iOS не влияет.

### Не-нативные

- `pubspec.yaml` + `pubspec.lock` — `patrol: 4.12.0` (dev), блок `patrol:` (package_name/bundle_id), пин пары с `patrol_cli 4.10.0` (D1).
- `lib/ui/keys.dart` — новый единый источник ключей (D5) + `key:` у ~20 виджетов сценария (login/home/invitation/domain/task). Ключ подсветки тайла шага 36 стал константой `UiKeys.taskTileHighlight` (`kinnee_task_tile_highlight`); `test/notification_tap_test.dart` обновлён на неё.
- `lib/notifications/push_notification_service.dart` — `showEvent` принял опциональный `payload` (аддитивно, обратная совместимость полная).
- `patrol_test/common.dart` — запуск РЕАЛЬНОГО приложения (Firebase + локальные уведомления + `pumpWidget(App)`; без `ensureInitialized`/`runApp` — по инструкции Patrol) и пользовательские действия: регистрация, вход, выход, ожидание готовности remote.
- `patrol_test/smoke_test.dart` — первый сценарий (см. ниже).
- `tool/run_patrol_smoke.sh`, `Makefile` (`patrol-smoke`/`patrol-smoke-debug`), `.gitignore` (`patrol_test/test_bundle.dart`, `.patrol.env`).
- `AGENTS.md` (раздел Тесты) и `docs/ai/05-build.md` («Patrol-тесты») — команды и грабли.
- `integration_test/` — не тронуты.

## Сценарий (patrol_test/smoke_test.dart, тег `smoke`)

Одно устройство, один тест (оркестратор стирает данные между тестами — путь не режется):

1. **A** регистрируется через UI («Новый пользователь»), показывает QR; payload тест строит той же продуктовой функцией (`InvitationService.acquaintanceQrPayload`) и передаёт «партнёру» — так пара не зависит от камеры (уточнение раздела 9).
2. **B** регистрируется, вводит payload руками в то же поле, что живой пользователь, отправляет знакомство; успех — по честному исходу отправки (галочка = подтверждение сервером, P0-8).
3. **A** возвращается входом по ID+секрету, принимает знакомство; общий домен на двоих — ассерт по модели (`participantsIds`).
4. **A** в домене создаёт список и задачу (UI: домен → «Добавить список задач» → диалог; FAB → ввод названия → IME done), в шторке деталей назначает исполнителем B (чип по имени — его User-модель приезжает по подписке).
5. **B** входит, принимает domainJoin из инбокса, ждёт задачу синком кластера (до 180 с).
6. **P0-уведомление**: приложение само показывает локальное уведомление с payload реального пуша; `pressHome` → `openNotifications()` → тап по системному уведомлению (`tapOnNotificationBySelector`, killer use case Patrol).
7. Диплинк `/tasklist/<id>?highlightTaskId=` (шаг 36): список открыт, тайл задачи пульсирует (`UiKeys.taskTileHighlight`), название задачи видно.

Селекторы — только `Key` из `lib/ui/keys.dart`; текст — только для содержимого, которое придумывает тест, и системного UI.

## CI

Джоба `patrol-test` (прекоммит, как тяжёлые джобы): JDK 21, Flutter 3.50.2 (пины проекта), Gradle-кеш общий с e2e-android, KVM, эмулятор `system-images;android-34;google_apis;x86_64`, `patrol_cli 4.10.0` через `dart pub global activate` (пин в шаге), `google-services.json` из секретов, прогрев Gradle (429-троттлинг Maven), `tool/run_patrol_smoke.sh` с `CLOSERS_*` из секретов; лог эмулятора — артефактом. Точка отказа — степ с таймаутом 35 мин (диагностика собирается всегда).

## Проверено

- `flutter pub get` — patrol 4.12.0 встаёт без конфликтов (patrol_finders 3.7.1, patrol_log 0.10.2).
- `flutter analyze` — 0 ошибок.
- `flutter test` — 961 passed / 4 skipped (после перевода теста подсветки на `UiKeys.taskTileHighlight`).
- [место для фермы/CI — заполняется по итогам прогона]

## Грабли, найденные по дороге

- Импорт keys.dart из `lib/ui/widgets/` — `../keys.dart` (одна ступень, не две); `lib/ui/ui.dart` экспортирует keys.dart — в файлы, импортирующие ui.dart, прямой импорт не нужен (unnecessary_import).
- Тесты шага 36 находили подсветку по хардкоду `ValueKey('task_tile_highlight')` — при введении UiKeys нужно обновлять и тесты, не только виджеты.

## Что осталось (вне этого PR)

- Живой пуш (релей/FCM) — гейт на ферме, два зелёных прогона подряд (раздел 9 дизайна); сценарий с тегом `push`.
- iOS: таргет `RunnerUITests` скриптом (xcodeproj gem), Podfile, `--release`, подпись `app.kinnee.mobile.RunnerUITests.xctrunner` — отдельный шаг, стеком на эту ветку.
- Продуктовое подключение локальных событий к `showEvent` (NotificationsBloc → системное уведомление) — требует решения о дедупликации с FCM-пушами; сейчас тест использует допустимый «мок»-триггер (решение №6).
