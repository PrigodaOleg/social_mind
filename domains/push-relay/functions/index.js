// # Релей пушей: входная точка Cloud Function.
//
// Триггер onValueWritten на models/<id>: там живут все модели (Task, Domain,
// User, ...), релей интересует только type == 'Task' (фильтр внутри
// handleModelWrite). Тонкая обвязка: снимки -> оркестратор -> транспорт.

const { onValueWritten } = require('firebase-functions/v2/database');
const { defineSecret, defineString } = require('firebase-functions/params');
const admin = require('firebase-admin');
const { getMessaging } = require('firebase-admin/messaging');

const { handleModelWrite } = require('./src/relay');
const { createTransport } = require('./src/transport');

admin.initializeApp();

// RuStore-канал: ID проекта не секрет (он же в клиентских dart-define),
// S2S-токен отправки - секрет (Secret Manager на деплое).
const rustoreProjectId = defineString('RUSTORE_PROJECT_ID');
const rustoreServiceToken = defineSecret('RUSTORE_SERVICE_TOKEN');

const transport = createTransport({
  fcmSend: (message) => getMessaging().send(message),
  getRustoreProjectId: () => rustoreProjectId.value(),
  getRustoreServiceToken: () => rustoreServiceToken.value(),
});

exports.pushRelay = onValueWritten(
  {
    ref: '/models/{modelId}',
    region: 'europe-west1', // регион прод-базы closers-cd24f-default-rtdb
    // instance не указываем: дефолтный экземпляр проекта (deploy всегда в closers-cd24f).
  },
  async (event) => {
    const modelId = event.params.modelId;
    const before = event.data && event.data.before ? event.data.before.val() : null;
    const after = event.data && event.data.after ? event.data.after.val() : null;

    const db = {
      get: async (path) => (await admin.database().ref(path).get()).val() ?? null,
      set: async (path, value) => { await admin.database().ref(path).set(value); },
      remove: async (path) => { await admin.database().ref(path).remove(); },
    };

    const sent = await handleModelWrite({ modelId, before, after, db, transport });
    if (sent > 0) {
      console.log(`pushRelay: ${modelId} -> ${sent} push(es)`);
    }
  });
