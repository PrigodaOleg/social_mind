// # Релей пушей: чистый диф моделей-задач.
//
// По паре "снимок до / снимок после" (или по сохраненному состоянию релея,
// которое устойчивее к повторным срабатываниям триггера) решает, какие
// бизнес-события породить. Никакого доступа к Firebase - только данные.

/**
 * Событие релея.
 * @typedef {Object} RelayEvent
 * @property {'task_assigned'|'task_completed'} kind
 * @property {string} executorId - для task_assigned: кому назначено.
 */

/**
 * Сравнить два снимка модели-задачи и вернуть список событий.
 * `before` может быть null (создание). Снимки - распарсенные JSON-значения
 * из RTDB (models/<id>), с полями type/title/executorId/isCompleted/parents.
 *
 * Семантика повторов: вызвавший триггер гарантирует "не более одного раза"
 * на запись, но события могут прийти повторно при сбоях доставки; оркестратор
 * сравнивает с сохраненным состоянием релея, здесь - чистая функция.
 *
 * @param {Object|null} before
 * @param {Object|null} after
 * @returns {RelayEvent[]}
 */
function interpretTaskChange(before, after) {
  if (after === null || after === undefined) return [];
  if (after.type !== 'Task') return [];

  const events = [];
  const prevExecutorId = (before && before.executorId) || '';
  const nextExecutorId = after.executorId || '';

  // Назначение исполнителя: создание задачи с исполнителем и любая смена.
  // Пустой executorId = снятие исполнителя - уведомления не порождает.
  if (nextExecutorId !== '' && nextExecutorId !== prevExecutorId) {
    events.push({ kind: 'task_assigned', executorId: nextExecutorId });
  }

  // Выполнение: false->true (у созданной сразу выполненной события нет).
  const wasCompleted = Boolean(before && before.isCompleted);
  if (!wasCompleted && after.isCompleted === true) {
    events.push({ kind: 'task_completed' });
  }

  return events;
}

/**
 * Извлечь id домена из parents модели (связь TaskList -> Domain: задача
 * наследует parents списока, значение связи - тип 'Domain').
 * @param {Object} task
 * @returns {string} '' если домена нет.
 */
function domainIdOf(task) {
  if (!task || !task.parents) return '';
  for (const [id, type] of Object.entries(task.parents)) {
    if (type === 'Domain') return id;
  }
  return '';
}

module.exports = { interpretTaskChange, domainIdOf };
