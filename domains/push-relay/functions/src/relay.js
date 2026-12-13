// # Релей пушей: оркестратор доставки интента.
//
// Контракт "доставь пуш адресату X": интент приходит из триггера
// (push_intents/<id>), здесь - правила получателя, выбор канала, отправка.
// Ядро переносимо: db и transport инъектируются, Firebase-специфика - только
// в адаптере (index.js). Моделей релей не знает: интерпретация бизнес-событий
// и получатели решаются на клиенте (см. domains/client event_interpreter.dart).
//
// Идемпотентность: триггер доставляет "хотя бы раз"; ack - удаление интента.
// Повторный триггер по удаленному ноду - no-op; повтор после падения до
// удаления - дубликат пуша (допустим, как и раньше).

const { shouldNotify } = require('./rules');
const { normalizeIntent } = require('./intents');

// Приоритет события: единый normal (срочности в событиях пока нет).
const EVENT_PRIORITY = 'normal';

/**
 * @typedef {Object} Db - минимальный интерфейс доступа к хранилищу
 * (реализация - admin.database() в адаптере).
 * get(path) -> Promise<any>; set(path, value) -> Promise<void>;
 * remove(path) -> Promise<void>.
 * @typedef {Object} Transport
 * send(provider, token, platform, data) -> Promise<{ok, invalidToken?}>
 */

/**
 * Обработать созданный интент. Вызывается из триггера push_intents/<id>.
 * @returns {Promise<{sent: number, ok: boolean}>} ok=false - интент
 *          малформленный (адаптеру следует удалить его молча).
 */
async function handleIntentCreated({ intentId, raw, db, transport }) {
  const intent = normalizeIntent(raw);
  if (!intent) return { sent: 0, ok: false };
  const uid = intent.targetUid;

  // Грубые правила получателя - единственная серверная фильтрация; точная
  // (типы событий, будущие статусы) - локально при получении.
  const rules = await db.get(`notification_rules/${uid}`);
  if (!shouldNotify(rules, intent.data.domainId || '', EVENT_PRIORITY)) {
    return { sent: 0, ok: true };
  }

  const devices = await db.get(`push_tokens/${uid}`);
  if (!devices || typeof devices !== 'object') return { sent: 0, ok: true };

  let sent = 0;
  const invalidTokens = [];
  for (const [deviceId, device] of Object.entries(devices)) {
    if (!device || !device.token) continue;
    const provider = device.provider || 'gms'; // легаси-записи без provider = gms
    const result = await transport(
      provider, device.token, device.platform || 'android', intent.data);
    sent += result.ok ? 1 : 0;
    if (result.invalidToken) invalidTokens.push(`push_tokens/${uid}/${deviceId}`);
  }

  // Невалидные токены удаляем, чтобы отправитель не гонял их каждый раз.
  for (const path of invalidTokens) {
    await db.remove(path);
  }
  return { sent, ok: true };
}

module.exports = { handleIntentCreated, EVENT_PRIORITY };
