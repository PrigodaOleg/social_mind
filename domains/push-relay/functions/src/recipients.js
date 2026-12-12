// # Релей пушей: получатели событий.
//
// Чистая функция: по снимкам задачи и домена решает, Кому слать.
// Философия: пуш - не путь данных; получатели определяются из публичных
// связей домена, а не из приватных данных пользователей.

const { domainIdOf } = require('./interpret');

/**
 * Список получателей для события.
 * @param {RelayEvent} event
 * @param {Object} task - снимок задачи (после изменения).
 * @param {Object|null} domain - снимок домена (models/<domainId>) или null.
 * @param {string} actorId - кто внес изменение (не получает собственное событие).
 * @returns {{recipients: string[], domainId: string}}
 */
function resolveRecipients(event, task, domain, actorId) {
  const domainId = domainIdOf(task);
  let recipients;
  if (event.kind === 'task_assigned') {
    recipients = [event.executorId];
  } else {
    // task_completed: участникам и наблюдателям домена. Актор не получает
    // собственное событие (страховка: локальная фильтрация уже отсекла,
    // серверная - не дублирует).
    const participants = (domain && domain.participantsIds) || [];
    const observers = (domain && domain.observersIds) || [];
    recipients = [...new Set([...participants, ...observers])];
  }
  return {
    recipients: [...new Set(recipients)].filter((id) => id && id !== actorId),
    domainId,
  };
}

module.exports = { resolveRecipients };
