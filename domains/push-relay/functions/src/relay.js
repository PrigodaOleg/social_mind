// # Релей пушей: оркестратор обработки записи задачи.
//
// Тонкий слой между триггером RTDB (index.js) и чистой логикой
// (interpret/recipients/rules). Все зависимости инъектируются, поэтому
// оркестратор тестируется юнит-тестами с фейками.
//
// Идемпотентность: RTDB-триггеры гарантируют доставку "хотя бы один раз" -
// событие может прийти повторно. Релей хранит обработанное состояние задачи
// в push_relay/<taskId> {executorId, isCompleted} и сравнивает НОВЫЙ снимок
// с ним, а не с before триггера: повторная доставка того же состояния
// событий не порождает. Гонка двух одновременных срабатываний возможна
// (худший случай - дубликат пуша), но не потеря.

const { interpretTaskChange, domainIdOf } = require('./interpret');
const { shouldNotify } = require('./rules');
const { resolveRecipients } = require('./recipients');

// Приоритет события: единый normal (срочности в бизнес-событиях пока нет -
// в гэп-листе "priority всегда normal").
const EVENT_PRIORITY = 'normal';

/**
 * Минимальный интерфейс доступа к RTDB (реализация - admin.database()).
 * @typedef {Object} Db
 * get(path) -> Promise<any>            // значение или null
 * set(path, value) -> Promise<void>
 * remove(path) -> Promise<void>
 */

/**
 * Транспорт отправки (реализация - transport.js).
 * @typedef {Object} Transport
 * send(provider, token, platform, data) -> Promise<{ok: boolean, invalidToken?: boolean}>
 */

/**
 * Обработать запись модели. Вызывается из триггера на models/<id>.
 *
 * @param {Object} args
 * @param {string} args.modelId
 * @param {Object|null} args.before - снимок до (из триггера; для первого
 *        срабатывания может быть state-agnostic).
 * @param {Object|null} args.after - снимок после.
 * @param {Db} args.db
 * @param {Transport} args.transport
 * @returns {Promise<number>} сколько пушей отправлено.
 */
async function handleModelWrite({ modelId, before, after, db, transport }) {
  // Удаление/пустая запись: чистим состояние релея, событий нет.
  if (after === null || after === undefined) {
    await db.remove(`push_relay/${modelId}`);
    return 0;
  }
  if (after.type !== 'Task') return 0;

  // База сравнения: сохраненное состояние релея устойчивее к повторным
  // срабатываниям, чем before триггера. Нет состояния (первый запуск
  // релея или чистая база) - берем before как есть.
  const state = await db.get(`push_relay/${modelId}`);
  const base = state || before;

  const events = interpretTaskChange(base, after);
  if (events.length === 0) {
    // Событий нет, но состояние могло устареть (например, смена названия) -
    // синхронизируем, чтобы будущие сравнения были точными.
    if (state && (state.executorId !== (after.executorId || '') ||
        state.isCompleted !== (after.isCompleted === true))) {
      await db.set(`push_relay/${modelId}`, relayStateOf(after));
    }
    return 0;
  }

  // Актор: реестр модели хранит транзакции с originatorId - берем последнюю.
  // Реестра может не быть (легаси/ручные правки в консоли) - fallback на
  // originatorId самой задачи.
  const actorId = await resolveActorId(db, modelId, after);
  // Имя актора для текстов: читаем модель пользователя. Не обязательно
  // существует (удаленный/левый uid) - fallback на пустую строку.
  const actorUser = actorId ? await db.get(`models/${actorId}`) : null;
  const actorName = (actorUser && actorUser.name) || '';

  let sent = 0;
  const invalidTokens = []; // [{path}]

  for (const event of events) {
    const domainId = domainOf(after);
    const domain = domainId ? await db.get(`models/${domainId}`) : null;
    const { recipients } = resolveRecipients(event, after, domain, actorId);
    const titleBody = titleAndBody(event, after, actorName);

    for (const uid of recipients) {
      // Грубые правила получателя - единственная серверная фильтрация;
      // точная (типы событий, будущие статусы) - локально при получении.
      const rules = await db.get(`notification_rules/${uid}`);
      if (!shouldNotify(rules, domainId, EVENT_PRIORITY)) continue;

      const devices = await db.get(`push_tokens/${uid}`);
      if (!devices || typeof devices !== 'object') continue;

      for (const [deviceId, device] of Object.entries(devices)) {
        if (!device || !device.token) continue;
        const provider = device.provider || 'gms'; // легаси-записи без provider = gms
        const result = await transport(
          provider, device.token, device.platform || 'android',
          { kind: event.kind, taskId: modelId, domainId,
            actorId, ...titleBody });
        sent += result.ok ? 1 : 0;
        if (result.invalidToken) invalidTokens.push(`push_tokens/${uid}/${deviceId}`);
      }
    }
  }

  // Невалидные токены (устройство отвязано/переустановлено) удаляем,
  // чтобы отправитель не гонял их каждый раз.
  for (const path of invalidTokens) {
    await db.remove(path);
  }

  await db.set(`push_relay/${modelId}`, relayStateOf(after));
  return sent;
}

function relayStateOf(task) {
  return { executorId: task.executorId || '', isCompleted: task.isCompleted === true };
}

async function resolveActorId(db, modelId, task) {
  try {
    const transactions = await db.get(`registries/${modelId}/transactions`);
    if (transactions && typeof transactions === 'object') {
      const indices = Object.keys(transactions).map(Number).sort((a, b) => a - b);
      const last = transactions[indices[indices.length - 1]];
      if (last && last.originatorId) return last.originatorId;
    }
  } catch (e) {
    // Реестра нет - не фатально, есть fallback ниже.
  }
  return task.originatorId || '';
}

function domainOf(task) {
  return domainIdOf(task);
}

// Тексты - по-русски (аудитория проекта); локализация на клиенте - будущий
// шаг (клиент знает kind и может подставить свои строки).
function titleAndBody(event, task, actorName) {
  const taskTitle = task.title || '';
  if (event.kind === 'task_assigned') {
    return {
      title: taskTitle,
      body: actorName ? `${actorName}: назначена задача` : 'Вам назначена задача',
    };
  }
  return {
    title: taskTitle,
    body: actorName ? `${actorName}: задача выполнена` : 'Задача выполнена',
  };
}

module.exports = { handleModelWrite, EVENT_PRIORITY };
