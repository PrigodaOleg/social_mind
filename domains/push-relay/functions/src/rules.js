// # Релей пушей: грубые правила уведомлений (серверная фильтрация).
//
// Клиент выгружает грубую часть правил в notification_rules/<uid>:
//   { "coarse_rules": [ {"sourceDomainIds": [...], "minPriority": "low",
//                        "action": "notify|silent|off"} ] }
// Семантика - как на клиенте (NotificationsRules.resolve): ПЕРВОЕ подошедшее
// правило определяет действие; ничего не подошло - off (не слать).
// Записи без поля action (легаси от старых клиентов) считаются notify.
// Нет записи пользователя вообще - слать (дефолтные правила клиента
// уведомляют о назначениях/приглашениях; они выгружаются в тот же формат).

// Порядок рангов соответствует NotificationPriority на клиенте.
const PRIORITY_RANK = { low: 0, normal: 1, high: 2 };

/**
 * @param {Object|null} rulesJson - значение notification_rules/<uid> или null.
 * @param {string} sourceDomainId - домен события ('' если не определился).
 * @param {'low'|'normal'|'high'} priority - приоритет события.
 * @returns {boolean} true - пуш слать.
 */
function shouldNotify(rulesJson, sourceDomainId, priority) {
  const rules = rulesJson && Array.isArray(rulesJson.coarse_rules)
    ? rulesJson.coarse_rules
    : [];
  if (rules.length === 0) return true; // нет грубых правил - решение за локальной фильтрацией

  const eventRank = PRIORITY_RANK[priority] ?? PRIORITY_RANK.normal;
  for (const rule of rules) {
    const domains = Array.isArray(rule.sourceDomainIds) ? rule.sourceDomainIds : [];
    if (domains.length > 0 && !domains.includes(sourceDomainId)) continue;
    const minRank = PRIORITY_RANK[rule.minPriority] ?? PRIORITY_RANK.low;
    if (eventRank < minRank) continue;
    // Первое подошедшее правило решает; без action - легаси, считаем notify.
    return (rule.action || 'notify') === 'notify';
  }
  return false; // правила есть, ни одно не подошло - off (зеркалит клиент)
}

module.exports = { shouldNotify, PRIORITY_RANK };
