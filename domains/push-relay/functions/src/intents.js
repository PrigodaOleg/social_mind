// # Релей пушей: нормализация клиентских интентов.
//
// Контракт (backend-нейтральный JSON, клиент пишет его в push_intents):
//   {
//     "targetUid": "user-id",       // кому
//     "kind": "task_assigned",      // тип бизнес-события (код, не текст)
//     "title": "...", "body": "...",// для локального показа на устройстве
//     "data": { "kind": "...", "modelId": "...", "domainId": "...",
//               "actorId": "..." } // плоская строковая карта - в пуш как есть
//   }
//
// Релей не знает ни одной модели: интерпретация событий и получатели
// решаются на клиенте (event_interpreter.dart), здесь только доставка.
// Данные, нужные релею сверх интента: грубые правила и токены получателя.

// Лимит payload'а FCM - 4KB на всё сообщение; оставляем запас на служебные
// поля. Clампим, а не отбраковываем: лучше урезанный текст, чем потерянный пуш.
const MAX_TEXT_LEN = 1024;
const MAX_DATA_ENTRIES = 32;

/**
 * @param {any} raw - распарсенное значение push_intents/<id>.
 * @returns {Object|null} нормализованный интент или null (молча удалить).
 */
function normalizeIntent(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const targetUid = typeof raw.targetUid === 'string' ? raw.targetUid : '';
  const kind = typeof raw.kind === 'string' ? raw.kind : '';
  if (targetUid === '' || kind === '') return null;

  const clamp = (v) => (typeof v === 'string' ? v.slice(0, MAX_TEXT_LEN) : '');
  const data = {};
  if (raw.data && typeof raw.data === 'object') {
    let n = 0;
    for (const [k, v] of Object.entries(raw.data)) {
      if (n >= MAX_DATA_ENTRIES) break;
      data[k] = String(v ?? '').slice(0, MAX_TEXT_LEN);
      n += 1;
    }
  }
  return {
    targetUid,
    kind,
    title: clamp(raw.title),
    body: clamp(raw.body),
    // Клиент показывает data['title']/data['body'] (см. PushNotificationService
    // _handlePushMessage) - тексты едут внутри data пуша.
    data: { kind, title: clamp(raw.title), body: clamp(raw.body), ...data },
  };
}

module.exports = { normalizeIntent, MAX_TEXT_LEN };
