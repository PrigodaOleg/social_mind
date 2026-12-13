// Тесты нормализации интентов.
const test = require('node:test');
const assert = require('node:assert');
const { normalizeIntent, MAX_TEXT_LEN } = require('../src/intents');

test('valid intent: normalized, title/body merged into data', () => {
  const intent = normalizeIntent({
    targetUid: 'u1', kind: 'task_assigned',
    title: 'Хлеб', body: 'Иван: назначена задача',
    data: { modelId: 't1', domainId: 'd1', actorId: 'u0' },
  });
  assert.equal(intent.targetUid, 'u1');
  assert.equal(intent.data.kind, 'task_assigned');
  assert.equal(intent.data.title, 'Хлеб');
  assert.equal(intent.data.body, 'Иван: назначена задача');
  assert.equal(intent.data.modelId, 't1');
});

test('missing targetUid or kind: null', () => {
  assert.equal(normalizeIntent({ kind: 'x' }), null);
  assert.equal(normalizeIntent({ targetUid: 'u1' }), null);
  assert.equal(normalizeIntent(null), null);
  assert.equal(normalizeIntent('junk'), null);
});

test('oversized texts clamped, not rejected', () => {
  const intent = normalizeIntent({
    targetUid: 'u1', kind: 'chat_message',
    title: 'x'.repeat(MAX_TEXT_LEN + 100), body: 'y'.repeat(MAX_TEXT_LEN + 100),
    data: {},
  });
  assert.equal(intent.data.title.length, MAX_TEXT_LEN);
  assert.equal(intent.data.body.length, MAX_TEXT_LEN);
});

test('non-string data values coerced, entries capped', () => {
  const big = {};
  for (let i = 0; i < 100; i++) big['k' + i] = i;
  const intent = normalizeIntent({ targetUid: 'u1', kind: 'x', data: big });
  assert.equal(Object.keys(intent.data).length, 35); // 32 cap + kind/title/body
  assert.equal(intent.data.k0, '0');
});

test('empty data: still carries kind/title/body', () => {
  const intent = normalizeIntent({ targetUid: 'u1', kind: 'x', title: 'T', body: 'B' });
  assert.deepEqual(intent.data, { kind: 'x', title: 'T', body: 'B' });
});
