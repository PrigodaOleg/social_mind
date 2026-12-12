const test = require('node:test');
const assert = require('node:assert');
const { resolveRecipients } = require('../src/recipients');

const task = { type: 'Task', parents: { d1: 'Domain' } };
const domain = { participantsIds: ['u1', 'u2'], observersIds: ['u3'] };

test('task_assigned goes only to executor', () => {
  const { recipients, domainId } = resolveRecipients(
    { kind: 'task_assigned', executorId: 'u2' }, task, domain, 'u0');
  assert.deepEqual(recipients, ['u2']);
  assert.equal(domainId, 'd1');
});

test('actor never receives own event', () => {
  const assigned = resolveRecipients({ kind: 'task_assigned', executorId: 'u0' }, task, domain, 'u0');
  assert.deepEqual(assigned.recipients, []);
  const completed = resolveRecipients({ kind: 'task_completed' }, task, domain, 'u2');
  assert.deepEqual(completed.recipients, ['u1', 'u3']);
});

test('task_completed: participants + observers, deduplicated', () => {
  const d = { participantsIds: ['u1', 'u2'], observersIds: ['u2', 'u3'] };
  const { recipients } = resolveRecipients({ kind: 'task_completed' }, task, d, 'u0');
  assert.deepEqual(recipients, ['u1', 'u2', 'u3']);
});

test('missing domain: completed event has no recipients', () => {
  const { recipients } = resolveRecipients({ kind: 'task_completed' }, task, null, 'u0');
  assert.deepEqual(recipients, []);
});

test('empty/unknown recipient ids filtered', () => {
  const { recipients } = resolveRecipients({ kind: 'task_assigned', executorId: '' }, task, domain, 'u0');
  assert.deepEqual(recipients, []);
});
