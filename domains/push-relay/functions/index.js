// # Релей пушей: адаптер Firebase RTDB.
//
// Единственный Firebase-специфичный файл: триггер на push_intents/<id>
// + реализация интерфейса db на admin SDK + каналы (FCM через admin).
// Ядро (src/relay.js) переносимо: при добавлении другого бэкенда пишется
// такой же маленький адаптер, ядро импортируется как есть.
//
// Клиент публикует интент {targetUid, kind, title, body, data} на каждое
// бизнес-событие (контракт - см. README и src/intents.js). Релей: правила
// получателя -> токены -> отправка -> удаление интента как ack.

const { onValueCreated } = require('firebase-functions/v2/database');
const { defineSecret, defineString } = require('firebase-functions/params');
const admin = require('firebase-admin');
const { getMessaging } = require('firebase-admin/messaging');

const { handleIntentCreated } = require('./src/relay');
const { createTransport } = require('./src/transport');

admin.initializeApp();

// RuStore-канал: ID проекта не секрет (он же в клиентских dart-define),
// S2S-токен отправки - секрет (Secret Manager на деплое). Default пустой,
// чтобы определение функции грузилось на эмуляторе и в CI без промптов.
const rustoreProjectId = defineString('RUSTORE_PROJECT_ID', { default: '' });
const rustoreServiceToken = defineSecret('RUSTORE_SERVICE_TOKEN');

// PUSH_RELAY_TRANSPORT=log - dry-run (проверка на эмуляторе): вместо
// отправки логируем сообщение. В проде не выставляется.
const dryRun = process.env.PUSH_RELAY_TRANSPORT === 'log';

const transport = dryRun
  ? async (provider, token, platform, data) => {
      console.log(`[dry-run] ${provider}/${platform} -> ${token}: ${JSON.stringify(data)}`);
      return { ok: true };
    }
  : createTransport({
      fcmSend: (message) => getMessaging().send(message),
      getRustoreProjectId: () => rustoreProjectId.value(),
      getRustoreServiceToken: () => rustoreServiceToken.value(),
    });

exports.pushRelay = onValueCreated(
  {
    ref: '/push_intents/{intentId}',
    // Регион прод-базы closers-cd24f-default-rtdb. На эмуляторе база
    // живет в us-central1 - там регион переопределяется окружением
    // (PUSH_RELAY_REGION=us-central1, см. tool/run_emulator_tests.sh),
    // иначе триггер не срабатывает ("region outside the database region").
    region: process.env.PUSH_RELAY_REGION || 'europe-west1',
    // instance не указываем: дефолтный экземпляр проекта (deploy всегда в closers-cd24f).
    // Потолок масштабирования (страховка от DDoS/бага клиента на Blaze):
    // пуш-доставка не требует параллелизма, интенты в очереди ждут - функция
    // догонит. Денег не добавляет: это предел, а не резерв (minInstances не ставим).
    maxInstances: 5,
    // Секрет - явно в dependency-массиве функции: одного defineSecret мало.
    // Без этого секрет не привязывается к функции (prod 14.12.2026: первый
    // деплой ушел с пустым secretEnvironmentVariables), runtimeValue() вернул
    // бы '' и RuStore-отправка падала бы по auth. На эмуляторе не ловилось:
    // dry-run transport токен не читает.
    secrets: [rustoreServiceToken],
  },
  async (event) => {
    const intentId = event.params.intentId;
    const raw = event.data ? event.data.val() : null;
    if (!raw) return; // удаление/re-fire - no-op

    const db = {
      get: async (path) => (await admin.database().ref(path).get()).val() ?? null,
      set: async (path, value) => { await admin.database().ref(path).set(value); },
      remove: async (path) => { await admin.database().ref(path).remove(); },
    };

    const { sent, ok } = await handleIntentCreated({ intentId, raw, db, transport });
    if (!ok) {
      console.warn(`pushRelay: malformed intent ${intentId}, dropping`);
    }
    // Ack: интент consumed - удаляем независимо от исхода отправки
    // (пуш не путь данных; потеря отправки не должна копить мусор в БД).
    await db.remove(`push_intents/${intentId}`);
    if (sent > 0) console.log(`pushRelay: ${intentId} -> ${sent} push(es)`);
  });
