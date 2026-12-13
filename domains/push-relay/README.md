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

Уровень 1 — юнит: `npm test` (node:test, ядро с фейками, 23 теста).

Уровень 1.5 — эмуляторы (functions + database, dry-run транспорт):

```bash
cd domains/push-relay
npm --prefix functions run test:emulator   # 9 кейсов: отправка, off-правила, ack, битый интент
```

Требует Java 21+ (database-эмулятор) и firebase-tools (npx). Транспорт в
dry-run логирует вместо отправки (`PUSH_RELAY_TRANSPORT=log`), регион функции
на эмуляторе — us-central1 (`.env.local`, gitignored).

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
`RUSTORE_PROJECT_ID` (defineString, default ''), секрет `RUSTORE_SERVICE_TOKEN`:

```bash
cd domains/push-relay
firebase functions:secrets:set RUSTORE_SERVICE_TOKEN
npm --prefix functions run deploy
```

## Известные ограничения (гэп-лист этапа F)

- Тексты на языке отправителя (RU), локализация по `kind` — будущий шаг.
- Интенты fire-and-forget: сбой записи интента при офлайне = потерянный пуш
  (данные при этом доедут при синке — пуш не путь данных).
- Нет `invitation`-интентов (приглашения публикуются после этапа D).
- Приоритет всегда normal; системной срочности (HIGH-канал Android /
  interruptionLevel iOS) нет.
