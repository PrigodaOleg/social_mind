# Push relay (Kinnee)

Серверный отправитель пушей: Firebase Cloud Function на RTDB-триггере.
Пуш — только UX-уведомление, не путь данных (local-first): содержимое
клиент добирает из локального хранилища.

## Архитектура

```
RTDB /models/<id> (onWrite)
        |
   index.js  (тонкая обвязка триггера)
        |
   src/relay.js  (оркестратор: идемпотентность, актор, имена, чистка токенов)
     |-- src/interpret.js    чистый диф: смена executorId -> task_assigned,
     |                                     isCompleted false->true -> task_completed
     |-- src/recipients.js   чистый выбор получателей (участники+наблюдатели - актор)
     |-- src/rules.js        чистая фильтрация по грубым правилам notification_rules/<uid>
     '-- src/transport.js    каналы: gms -> FCM HTTP v1 (firebase-admin),
                                       rustore -> RuStore Push Kit S2S
```

Чистое ядро (interpret/recipients/rules/relay) не знает о Firebase —
тестируется `npm test` (node:test, без эмулятора).

## Контракт

- **События**: `task_assigned` (создание задачи с исполнителем или смена
  `executorId`; снятие исполнителя события не порождает) и `task_completed`
  (`isCompleted` false→true). Семантика зеркалит локальный интерпретатор
  клиента (`domains/client/lib/state/notifications/event_interpreter.dart`).
- **Payload** — data-only, плоские строки:
  `{kind, taskId, domainId, actorId, title, body}`. Клиент показывает
  `data['title']`/`data['body']` локально (см. `PushNotificationService`).
- **Получатели**: task_assigned → executor; task_completed →
  participants+observers домена (по `parents` задачи); актор никогда не
  получает собственное событие.
- **Фильтрация**: грубые правила `notification_rules/<uid>` (первое подошедшее
  правило решает, как `NotificationsRules.resolve` на клиенте; записи без
  `action` — легаси = notify; нет записи = слать). Точная фильтрация —
  локально при получении.
- **Каналы**: `push_tokens/<uid>/<deviceId>` `{token, platform, provider}`;
  записи без `provider` = gms. Невалидные токены (FCM
  `registration-token-not-registered`) удаляются.
- **Идемпотентность**: RTDB-триггер доставляет «хотя бы раз»; обработанное
  состояние задачи хранится в `push_relay/<taskId>` `{executorId, isCompleted}`,
  повторная доставка того же состояния событий не порождает. Гонка двух
  одновременных срабатываний (худший случай — дубликат пуша) допустима.
- **Приоритет**: всегда normal (срочности в событиях пока нет — гэп-лист).

## Конфигурация

- Проект: `closers-cd24f`, база europe-west1 (регион задан в index.js).
- Параметры: `RUSTORE_PROJECT_ID` (defineString, не секрет), секрет
  `RUSTORE_SERVICE_TOKEN` (S2S-отправка RuStore) — при деплое:

```bash
cd domains/push-relay
firebase functions:secrets:set RUSTORE_SERVICE_TOKEN
npm --prefix functions run deploy
```

- Тексты уведомлений сейчас по-русски, захардкожены в relay.js
  (`titleAndBody`); локализация на клиенте по `kind` — будущий шаг.

## Тесты

```bash
cd domains/push-relay/functions
npm install
npm test
```

Интеграционный прогон — на эмуляторе (`npm run serve`, функции + database);
нужен firebase-tools (пока не настроен).
