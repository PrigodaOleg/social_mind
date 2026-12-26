# Шаг 50 — Релиз-инфраструктура: TestFlight, RuStore, Google Play

Дата: 24–25.12.2026. PR: [#172](https://github.com/PrigodaOleg/social_mind/pull/172) (`feat/release-infra`, не мержить до зелёного CI и ревью).

## Задача

Дизайн + автоматизируемая часть релиз-инфраструктуры в одном PR: AAB-джоба CI, политика
versionCode/versionName (один источник, монотонная схема, тэг = точка выката), RuStore-скрипт
загрузки черновика через S2S API, чек-лист ручного выката, вердикт по `ios-testflight.yml`.
Ручные шаги первого выката НЕ автоматизируются (первый раз руками).

## Что сделано (автоматизируемая часть)

### 1. Единый источник версии — `tool/release_version.sh` (новый)

- **versionName**: HEAD на тэге `vX.Y.Z` → `X.Y.Z` (**тэг = точка выката**); без тэга —
  `<база из pubspec>-dev.<короткий sha>` (база сейчас `1.0.0`). Флаг `--numeric` — только
  цифры и точки (требование App Store Connect к `CFBundleShortVersionString`: dev-вариант
  `1.0.0-dev.abc` был бы отклонён на upload).
- **versionCode — монотонный, один на все три витрины**: минуты эпохи `floor(unix / 60)`.
  Без счётчиков и состояния: строгая монотонность выполняется всегда. ~30 млн на 12.2026,
  рост 1440/сутки, потолок Google Play 2 100 000 000 достигается через ~3900 лет. Коллизия
  возможна только у двух сборок в одну минуту — повторить сборку через минуту. Переопределение
  для воспроизводимой сборки: `RELEASE_BUILD_CODE=N`.
- Режимы: без флага (`NAME=/CODE=`), `--flutter` (`--build-name=X --build-number=Y`),
  `--flutter --numeric`, `--json`. Требует `fetch-depth: 0` (тэги), иначе dev-fallback.
- Причина «минуты эпохи», а не дата `YYYYMMDD`: дата даёт коллизию всех сборок дня
  (Google Play и RuStore отвергают повторный versionCode); схема с дневным счётчиком требует
  внешнего состояния, которого у нас нет. Epoch-секунды не годятся (1.8e9 близко к потолку Play).

### 2. AAB-джоба в CI — `.github/workflows/dart.yml`

- В джобе `build`: checkout `fetch-depth: 0`; шаг **«Resolve release version»** кладёт
  `RELEASE_VERSION_FLAGS/NAME/CODE` в `GITHUB_ENV`; APK и **AAB** собираются с явными
  `--build-name/--build-number` из скрипта — витрины не разъезжаются.
- `flutter build appbundle` идёт **после APK в той же джобе** (тёплый Gradle-кеш, отдельной
  тяжёлой джобы не нужно), артефакт `Kinnee-AAB` → `build/app/outputs/bundle/release/*.aab`
  (`if-no-files-found: error` + шаг проверки наличия). dart-defines — те же `CLOSERS_*`, что у APK.

### 3. RuStore-скрипт — `tool/rustore_draft_upload.py` (новый)

Черновик бета-версии через **Public (S2S) API** (не путать с push-токеном `RUSTORE_SERVICE_TOKEN`
— это другая сущность, для релея): токен `POST /public/auth/` (RSA-SHA512 подпись keyId+timestamp,
ttl 900 с), `POST /public/v1/application/<pkg>/version` (BETA-черновик; RuStore сам удаляет
прежний черновик), загрузка APK (`.../version/<id>/apk?isMainApk=true`). Эндпоинты и формат
подписи — по официальной документации (public-api-m.rustore.ru; подпись — `openssl dgst -sha512
-sign`, совместимо с LibreSSL на macOS и OpenSSL 3 на CI; DER-ключ из консоли конвертируется в PEM).

- **Секреты только из env** (в коде не хранятся и не печатаются; ключ читается через временный
  файл 0600, удаляется в finally): `RUSTORE_API_TOKEN` (готовый токен) либо
  `RUSTORE_KEY_ID` + `RUSTORE_PRIVATE_KEY_B64` (строка Base64 из консоли) / `RUSTORE_PRIVATE_KEY_FILE`.
- Режимы: `--check-auth` (проверка ключа без мутаций), `--dry-run` (без сети), полный прогон:
  `make rustore-draft APK=<путь> WHATS_NEW="..."`.
- Проверено локально: dry-run без секретов даёт внятную ошибку (exit 1), подпись верифицирована
  openssl на одноразовом тестовом ключе (PEM и Base64-DER), негативный тест отвергается.
- Ограничения API (в --help и подсказках): нужен ключ **Publish API** (консоль → Инструменты →
  S2S API; до 5 ключей на проект); у приложения должна быть **активная версия** (первый черновик
  — руками через консоль; наш черновик от 12.12 модерацию не проходил, активной версии пока нет);
  один черновик на приложение (новый удаляет прежний); APK становится виден в консоли только
  после отправки на модерацию; APK должен быть выше активной версии по versionCode.

### 4. `ios-testflight.yml` — версия по политике

`--build-number=${{ github.run_number }}` заменён на `tool/release_version.sh --flutter --numeric`
(шаг «Resolve release version», `fetch-depth: 0`). Раньше build-номер = номер рана воркфлоу
(1.0.0 (4), затем миллиарды) — не монотонно относительно схемы витрин и не связан с тэгом.

### 5. Makefile

`build-aab` (AAB как в CI), `build-ipa` (подписанный IPA для ручного TestFlight-выката, версия
`--numeric`), `release-version` (показать NAME/CODE HEAD), `rustore-draft`; `build-apk` теперь
тоже с версией из скрипта.

### 6. Документация

`docs/ai/05-build.md` — новый раздел «Релизные версии и витрины (шаг 50)»; AGENTS.md — строка
в «CI/мерж»; поправлена пометка «CI-билд — run_number» в разделе TestFlight.

### 7. Проба macOS-раннера — `.github/workflows/macos-runner-probe.yml` (новый)

Dispatch-only; ожидание раннера ограничивает сам GitHub (~15 минут в queued, затем cancel
с аннотацией «not acquired by Runner»), лимит джобы страхует только зависание уже
стартовавшей. Вердикт по живому прогону — ниже.

## Вердикт: `ios-testflight.yml` на macOS-раннере

- Факт: 11–13.12.2026 воркфлоу работал на `macos-latest` (успехи, последний — run 49151290364,
  23m27s); 17.12.2026 iOS-джобы dart.yml перестали получать раннер (15 мин тишины →
  «not acquired by Runner», PR #120) и отключены. `ios-testflight.yml` после 13.12 не запускался.
- Живая проверка: **run 51666982781** (dispatch на ветку PR, 24.12): джоба `upload-testflight`
  продержалась в `queued` 15 минут (21:06→21:21 UTC) и завершилась `cancelled` с аннотацией
  GitHub «The job was not acquired by Runner of type hosted even after multiple attempts»
  (со служебным примечанием про ограниченную ёмкость hosted macOS-раннеров). Ни один шаг
  воркфлоу не стартовал (steps пуст).
- **Вердикт: macOS-раннеры НЕ выдаются** — та же картина, что при отключении iOS-джоб dart.yml
  (PR #120, 17.12). `ios-testflight.yml` нежизнеспособен, пока GitHub не вернёт hosted-ёмкость
  или не появится self-hosted раннер. **Путь на первый раз — ручной** (чек-лист выше).
  Периодическая проверка — `gh workflow run macos-runner-probe.yml` (после мержа PR; проба
  dispatch-only и ничего не собирает). При положительном результате: вернуть iOS-джобы
  dart.yml (`if: false` снять) и пользоваться ios-testflight.yml как до 17.12.

## Чек-лист ручного выката (первый раз — все каналы руками)

### Общий гейт (перед любым выкатом)

1. Зелёный CI на main (PR смержен; мерж — только после ревью и зелёного CI).
2. User-scenario прогон на ферме (реестр #155) на сборке из будущего тэга.
3. Тэг = точка выката: `git tag vX.Y.Z && git push origin vX.Y.Z` на main. Версия билда:
   `make release-version` (NAME — из тэга; CODE — минуты эпохи, одинаковый на всех витринах).
4. **Артефакт именно тэга**: push тэга сам ничего не собирает (тяжёлые джобы dart.yml
   запускаются только на PR и dispatch). Получить тэговую сборку: Actions → Kinnee Flutter →
   Run workflow с **ref = vX.Y.Z** (workflow_dispatch проходит гейт сборки, fetch-depth 0
   видит тэг → versionName/versionCode из тэга) → артефакты `Kinnee` / `Kinnee-AAB`; либо
   локально из чекаута тэга: `make build-apk` / `make build-aab` / `make build-ipa`.
   Артефакты PR-ранов — dev-версии (`1.0.0-dev.<sha>`), **в витрины не заливать**.
5. Напоминание: прод-Firebase данные/правила/релей не трогаем — релиз не меняет бэкенд.

### 1. TestFlight (iOS) — через VPN

1. VPN включён (App Store Connect из РФ недоступен напрямую).
2. Из тэга: `git checkout vX.Y.Z`, `make build-ipa` (секреты в `/tmp/pw-secrets/build.env`,
   подпись — платный team LS85K822Y3 в Xcode; `ios/ExportOptions.plist` уже настроен).
   Альтернатива позже: dispatch `ios-testflight.yml` с ref vX.Y.Z (артефакт `kinnee-ipa-*`) —
   только когда проба macos-runner-probe покажет, что раннеры вернулись.
3. Upload: Xcode Organizer (Window → Organizer → Distribute App → App Store Connect) или
   Transporter с `.ipa` из `build/ipa/`.
4. App Store Connect → «Мои приложения» → Kinnee → вкладка **TestFlight**: дождаться
   обработки билда (5–30 мин; при вопросе export-compliance ответить «нет криптографии
   сверх системной» — HTTPS-исключения уже стандартные).
5. Внутренняя группа: добавить тестировщиков (e-mail) или включить существующих; билд →
   «Добавить тестировщиков». Пуш-инфраструктура iOS уже работает (APNs, FCM v1).
6. Проверить на устройстве: сборка ставится, логин/синк/пуши живые; при краше смотреть
   `build_version` в `.ips` — версия из тэга/минуты эпохи, чтобы понять, ЧЕЙ билд упал.

### 2. RuStore (Android) — черновик/бета-трек

1. Консоль RuStore ([console.rustore.ru](https://console.rustore.ru)) → приложение
   `app.kinnee.mobile`. Push-канал уже заведён (проект `2xgby8Rh…`, SHA-256 подписи
   debug.keystore в консоли) — внутренний тест пушей работает как у всех через релей.
2. APK ТЭГОВОЙ сборки (гейт 4: dispatch dart.yml с ref vX.Y.Z или `make build-apk` из
   чекаута тэга; артефакты PR-ранов — dev-версии, в витрины не заливать). split-per-abi:
   для витрины достаточно `app-arm64-v8a-release.apk`; при желании добавить `armeabi-v7a`
   вторым файлом (`isMainApk` — arm64). versionCode должен быть ВЫШЕ активной версии
   (минуты эпохи это обеспечивают).
3. Черновик версии: загрузить APK, заполнить «Что нового» (или что не подтянулось из
   активной версии), выбрать **бета-тестирование** (внутренний трек) → отправить на
   модерацию. Загруженный через API файл виден в консоли только после модерации — при
   ручной загрузке виден сразу.
4. Второй раз: `RUSTORE_KEY_ID` + `RUSTORE_PRIVATE_KEY_B64` (ключ Publish API из консоли →
   Инструменты → S2S API) в env → `python3 tool/rustore_draft_upload.py --check-auth`, затем
   `make rustore-draft APK=... WHATS_NEW="..."`. Секреты в чат/логи не вставлять.
5. Проверить на устройстве (AYYA/POCO — RuStore установлен): установка, пуши через релей.

### 3. Google Play (Android) — с нуля, первый раз

1. Аккаунт Play Console (разовый взнос $25) — проверить, что есть; приложение
   `app.kinnee.mobile` зарегистрировать (название, категория, политика конфиденциальности —
   страница уже есть на лендинге kinnee.app, если нет — завести).
2. Play App Signing: оставить ключ по умолчанию (upload key) или загрузить свой; SHA-1/SHA-256
   upload-ключа понадобятся для Firebase (Google Sign-In, если заведём) — зафиксировать в секретах.
3. AAB тэговой сборки — артефакт **`Kinnee-AAB`** из dispatch dart.yml с ref vX.Y.Z (гейт 4)
   или локально `make build-aab` из чекаута тэга → создание приложения →
   Production/Internal testing: **Internal testing** → новый релиз → загрузить `.aab` →
   список тестировщиков (e-mail) → сохранить и запустить тест.
4. Первичная публикация приложения проходит модерацию (может занять **дни**) — заложить
   время; до её прохождения внутренний трек недоступен.
5. После первых выкатов: если автоматизация заливки через Play API нужна — создать
   service account в консоли и добавить CI-джобу (отдельный шаг, не в этом PR).

### 4. После первых ручных выкатов

- Добавить `RUSTORE_KEY_ID` + `RUSTORE_PRIVATE_KEY_B64` в GitHub-секреты (если черновик
  RuStore делаем из CI), вернуть iOS-джобы dart.yml при живом раннере (`gh workflow run
  macos-runner-probe.yml` — проба из этого PR).
- versionCode следующих сборок всегда из `tool/release_version.sh` (не из pubspec и не из
  run_number): pubspec-номер (`1.0.0+1`) теперь только база dev-versionName.

## Открытые вопросы (пользователю)

1. Play Console: аккаунт есть? Приложение `app.kinnee.mobile` зарегистрировано? upload-key решение?
2. Ключ Publish API RuStore: создать в консоли (Инструменты → S2S API) при первом же
   автоматизированном черновике; срок действия — проверить при создании.
3. Для витрин одна иконка/скриншоты: у RuStore и Play свои требования к размерам —
   готовить из текущих ассетов (лендинг/иконка iOS).

## Что НЕ тронуто

- Нативные каталоги (`android/`, `ios/`, …): **дифф пуст** — AAB не потребовал изменений
  (flutter-gradle плагин собирает appbundle тем же профилем release).
- Прод-Firebase данные, релей, правила RTDB — не менялись.
- Триггеры релизных публикаций (TestFlight остаётся dispatch/push в `release/testflight`;
  автоматических публикаций на мерж нет).

## Проверки

- YAML всех воркфлоу валиден (pyyaml); `release_version.sh` прогнан в 6 режимах (тэг/dev/
  numeric/json/override/граница кода); `rustore_draft_upload.py`: py_compile, dry-run с
  секретами и без, подпись верифицирована openssl (PEM + Base64-DER), негативный тест;
  Makefile цели `make -n` + help.
- **CI PR #172 — зелёный** (после мержа origin/main #167/#161, затем #168/#165 в ветку:
  конфликты AGENTS.md/00-index.md разрешены union'ом; затем применены правки ревью).
  Зелёные раны подряд: 51666985929 (head 2781b1e), 51669906779 (051fc9f), 51673636441
  (8ba47d3), **51833146362 (head cab3354, 8/8 джоб: build 14m47s и все e2e; build-ios и
  e2e-ios-simulator — skipping как задумано)**. AAB-джоба подтверждена: артефакт
  **Kinnee-AAB (96 МБ)** опубликован, в логе сборки флаги версии из скрипта
  (`--build-name=1.0.0-dev.06de50f --build-number=29969115`; SHA в имени — merge-коммит
  PR, отличается от HEAD ветки).
- Попутно пойман и закрыт **день-зависимый фейл CI** (не релиз-код): юнит-тест таймлайна
  из #168 «окна „Все свободны“…» (группа «Полировка 13») падал каждую пятницу — демо-граф
  строится относительно `DateTime.now()` и на «сегодня» добавляет коллизии (14:00–17:00,
  репетиция 18:20–21:30), а тест смотрел пятницу текущей недели. Фикс: по пятницам
  viewed-день — среда той же недели (состав тот же), гоч — в docs/ai/10-timeline.md
  «Тест-гочи». Локально в пятницу — All tests passed; прогон по 7 дням × 3 времени —
  21/21, защищаемая семантика регресса сохранена. Для #171 (feat/patrol-setup): обходной
  skip в этот же тест при мерже заменить этой правкой (скип снимает проверку регресса).
- Ревью (approve, без блокирующих) закрыто в этом же PR: один вызов release_version.sh
  в dart.yml (NAME/CODE/FLAGS из одной минуты), проверка AAB без aapt2 (на .aab не
  работает), тэговые артефакты в чек-листе (гейт 4), валидация аргументов
  release_version.sh (одинокий --numeric, лишние аргументы), внятные ошибки
  rustore_draft_upload.py (URLError, битый Base64, отсутствие openssl, недоступный
  @файл), точные формулировки про timeout пробы и источники build_version.
