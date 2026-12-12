// Тесты чистого дифа задач (node:test).
const test = require('node:test');
const assert = require('node:assert');
const { interpretTaskChange, domainIdOf } = require('../src/interpret');

const task = (over = {}) => ({ type: 'Task', title: 'Задача', executorId: '', isCompleted: false, parents: {}, originatorId: 'u0', ...over });

test('created without executor: no events', () => {
  assert.deepEqual(interpretTaskChange(null, task()), []);
});

test('created with executor: task_assigned', () => {
  const events = interpretTaskChange(null, task({ executorId: 'u1' }));
  assert.equal(events.length, 1);
  assert.equal(events[0].kind, 'task_assigned');
  assert.equal(events[0].executorId, 'u1');
});

test('executor assigned to existing task', () => {
  const events = interpretTaskChange(task(), task({ executorId: 'u2' }));
  assert.equal(events[0].kind, 'task_assigned');
  assert.equal(events[0].executorId, 'u2');
});

test('reassignment: fires for the new executor', () => {
  const events = interpretTaskChange(task({ executorId: 'u1' }), task({ executorId: 'u2' }));
  assert.equal(events[0].executorId, 'u2');
});

test('executor removed: no events', () => {
  assert.deepEqual(interpretTaskChange(task({ executorId: 'u1' }), task()), []);
});

test('completion: false->true fires task_completed', () => {
  const events = interpretTaskChange(task(), task({ isCompleted: true }));
  assert.equal(events.length, 1);
  assert.equal(events[0].kind, 'task_completed');
});

test('already completed rewrite: no events', () => {
  assert.deepEqual(interpretTaskChange(task({ isCompleted: true }), task({ isCompleted: true })), []);
});

test('un-completion: no events', () => {
  assert.deepEqual(interpretTaskChange(task({ isCompleted: true }), task()), []);
});

test('created completed: completion event (mirrors client interpreter)', () => {
  const events = interpretTaskChange(null, task({ isCompleted: true }));
  assert.deepEqual(events.map((e) => e.kind), ['task_completed']);
});

test('title change alone: no events', () => {
  assert.deepEqual(interpretTaskChange(task({ title: 'a' }), task({ title: 'b' })), []);
});

test('assigned and completed in one write: both events', () => {
  const events = interpretTaskChange(task(), task({ executorId: 'u1', isCompleted: true }));
  assert.deepEqual(events.map((e) => e.kind), ['task_assigned', 'task_completed']);
});

test('non-task model ignored', () => {
  assert.deepEqual(interpretTaskChange(null, { type: 'Domain' }), []);
  assert.deepEqual(interpretTaskChange(null, { executorId: 'u1' }), []);
});

test('deletion ignored', () => {
  assert.deepEqual(interpretTaskChange(task(), null), []);
});

test('domainIdOf: finds Domain in parents', () => {
  assert.equal(domainIdOf(task({ parents: { tl1: 'TaskList', d1: 'Domain' } })), 'd1');
  assert.equal(domainIdOf(task()), '');
  assert.equal(domainIdOf(task({ parents: { tl1: 'TaskList' } })), '');
});
