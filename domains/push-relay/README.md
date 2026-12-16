# Push relay (Kinnee)

Серверный отправитель пушей. Архитектурное решение (13.12): **клиент публикует
интенты, релей — модельно-независимый «насос»**. Пуш — только UX-уведомление,
не путь данных (local-first): содержимое клиент добирает из локального
хранилища.

## Архитектура

```
Приложение (любая платформа)
  |  интерпретация СВОИХ изменений: domains/client
  |  lib/notifications/push_intent_publisher.dart
  |  (задача назначена/выполнена -> интенты получателям)
  v
RTDB /push_intents/<id>  {targetUid, kind, title, body, data}
  |
index.js  (адаптер Firebase: триггер + db на admin SDK; ~50 строк)
  |
src/relay.js   ядро: правила получателя -> каналы -> отправка (переносимо,
  |            db/transport инъектируются, Firebase-специфики - ноль)
  |-- src/intents.js   нормализация интента (clamp под 4KB FCM)
  |-- src/rules.js     грубые правила notification_rules/<uid>
  '-- src/transport.js gms -> FCM HTTP v1 (Android data-only; iOS/macOS
  |                      notification + contentAvailable - гибрид),
                        rustore -> RuStore Push Kit S2S
```

**Почему так**: новые типы моделей (цели, списки покупок, желания, настроение,
будущие чаты) расширяются ТОЛЬКО в клиентском интерпретаторе — функцию
передеплоивать не нужно. При добавлении другого бэкенда (Firestore, Appwrite)
меняется только адаптер-файл (~30 строк: триггер + db на SDK того бэкенда);
ядро и транспорт переезжают как есть. Тексты пуша строит клиент (локаль
отправителя — известное ограничение, аудитория RU).

## Контракт интента (backend-нейтральный JSON)

```json
{
  "targetUid": "user-id",
  "kind": "task_assigned",
  "title": "Хлеб",
  "body": "Иван: назначена задача",
  "data": {"kind": "task_assigned", "modelId": "...", "domainId": "...", "actorId": "..."}
}
```

- `title`/`body` едут и внутри `data` — клиент показывает
  `data['title']`/`data['body']` (см. `PushNotificationService`).
- **Показ по платформам** (device-диагностика 13.12): Android получает
  data-only — уведомление показывает клиент (форграунд `onMessage`, фон
  `onBackgroundMessage`). iOS/macOS получают notification payload
  (title/body) + `contentAvailable`: локальный show клиента в форграунде
  iOS глушится delegate'ом firebase_messaging, баннер показывает только
  система (форграунд — `setForegroundNotificationPresentationOptions`,
  фон/локскрин — без делегата); `data` при этом доезжает в Dart.
- **Получатель** решён клиентом; релей только фильтрует грубыми правилами
  `notification_rules/<uid>`: первое подошедшее правило решает (семантика
  `NotificationsRules.resolve` клиента), записи без `action` — легаси = notify,
  нет записи = слать.
- **Каналы**: `push_tokens/<uid>/<deviceId>` `{token, platform, provider}`;
  записи без `provider` = gms. Невалидные токены (FCM
  `registration-token-not-registered`) удаляются.
- **Идемпотентность**: триггер доставляет «хотя бы раз»; ack — удаление
  интента. Повтор после падения до удаления — дубликат пуша (допустим).
- **Приоритет**: всегда normal (срочности в событиях пока нет — гэп-лист).

## Проверка

Уровень 1 — юнит: `npm test` (node:test, ядро с фейками + манифест адаптера, 26 тестов).

Уровень 1.5 — эмуляторы (functions + database, dry-run транспорт):

```bash
cd domains/push-relay
npm --prefix functions run test:emulator   # 9 кейсов: отправка, off-правила, ack, битый интент
```

Требует Java 21+ (database-эмулятор) и firebase-tools (npx). Транспорт в
dry-run логирует вместо отправки (`PUSH_RELAY_TRANSPORT=log`), регион функции
на эмуляторе — us-central1 (`.env.local`, gitignored). Секрет из манифеста
(`secrets: [...]`) эмулятор берёт из `functions/.secret.local` (gitignored);
харнесс создаёт его с фиктивным токеном сам, а для `npm run serve` руками
положите туда `RUSTORE_SERVICE_TOKEN=<любое значение>` — иначе CLI спросит
секрет интерактивно.

Уровень 2 — полный цикл «действие в приложении → интент → релей» (вручную):

```bash
cd domains/client
INCLUDE_PUSH_RELAY=1 tool/run_auth_e2e_tests.sh --platform android --interactive
```

Подключает функции к тем же эмуляторам, что и приложение: назначь задачу в UI
— в логе эмулятора (`domains/client/.dart_tool/firebase_emulator/firebase.log`)
появится `[dry-run] gms/android -> <токен>`.

## Конфигурация (прод)

Проект `closers-cd24f`, база europe-west1 (регион задан в index.js;
`PUSH_RELAY_REGION` переопределяется только на эмуляторе). Параметры:
`RUSTORE_PROJECT_ID` (defineString, default ''), секрет `RUSTORE_SERVICE_TOKEN`.

Задеплоено 14.12.2026 (первый прод-деплой): `pushRelay@europe-west1`, 2nd Gen,
Node 24, `maxInstanceCount: 5`, `minInstances` 0, 256Mi, retry off, секрет
привязан (version 1), cleanup policy для `gcf-artifacts` (образы старше 1 дня).

### Рецепт деплоя и грабли

```bash
cd domains/push-relay
# 0. functions/.env.local (флаги эмулятора: dry-run, us-central1) на время
#    деплоя должен быть переименован - иначе сухой режим уедет в прод.
firebase functions:secrets:set RUSTORE_SERVICE_TOKEN --data-file <файл-без-перевода-строки>
firebase deploy --only functions --project closers-cd24f --non-interactive
firebase functions:artifacts:setpolicy --location europe-west1 --force
```

- **Авторизация**: только `firebase login` под аккаунтом-владельцем проекта.
  SA-ключ (`firebase-adminsdk`) для функций не годится — узкие роли: не может
  ни включить API, ни читать статус сервисов.
- **`defineSecret` мало** — секрет обязан быть в опции `secrets: [...]` функции
  («dependency-массив» SDK 6.x). Иначе деплой проходит, но уходит с пустым
  `secretEnvironmentVariables`, и `.value()` возвращает ''. На эмуляторе не
  ловится (dry-run транспорт токен не читает) — поэтому манифест проверяется
  юнит-тестом (`test/index.test.js`).
- **Не запускать `firebase functions:secrets:access`**: эта команда печатает
  значение секрета в терминал. Для метаданных — `functions:secrets:describe`.
- **Секрет пиннится на версию**: после ротации токена RuStore —
  `secrets:set` (новая версия) и повторный деплой.
- **Рантайм**: Node 20 выведен из эксплуатации 30.10.2026 — деплой падает на
  старте. Поддерживаемые: 22, 24 (в `engines` и в `package-lock.json`).
- **Первый деплой в проекте**: CLI включает нужные API, но сервис-агент
  Eventarc получает права не сразу — «Permission denied while using the
  Eventarc Service Agent … Retry the deployment in a few minutes»: подождать
  ~3 минуты и повторить.
- **Cleanup policy** — образы в Artifact Registry не нужны работающей функции
  (Cloud Functions хранит свою копию), политика только экономит хранилище.

### Проверка в проде

- Конфиг: `GET cloudfunctions.googleapis.com/v2/projects/closers-cd24f/locations/europe-west1/functions/pushRelay`
  (OAuth-токен владельца): `serviceConfig.maxInstanceCount == 5`,
  `secretEnvironmentVariables` содержит `RUSTORE_SERVICE_TOKEN`.
- Логи: `firebase functions:log --only pushRelay -n 20`.
- E2e: положить интент в `push_intents/<id>` (REST, токен со scope
  `firebase.database`); функция удаляет его как ack за ~5 с. Получатель без
  токенов — проверка триггера без пушей; реальный push — только на тестовое
  устройство.

## Известные ограничения (гэп-лист этапа F)

- Тексты на языке отправителя (RU), локализация по `kind` — будущий шаг.
- Интенты fire-and-forget: сбой записи интента при офлайне = потерянный пуш
  (данные при этом доедут при синке — пуш не путь данных).
- Нет `invitation`-интентов (приглашения публикуются после этапа D).
- Приоритет всегда normal; системной срочности (HIGH-канал Android /
  interruptionLevel iOS) нет.
