// Тесты intent-насоса: правила, каналы, чистка токенов, ack.
const test = require('node:test');
const assert = require('node:assert');
const { handleIntentCreated } = require('../src/relay');

function fakeDb(initial = {}) {
  const store = { ...initial };
  const removed = [];
  return {
    store,
    removed,
    async get(path) { return store[path] ?? null; },
    async set(path, value) { store[path] = value; },
    async remove(path) { delete store[path]; removed.push(path); },
  };
}

function fakeTransport(log = []) {
  return async (provider, token, platform, data) => {
    log.push({ provider, token, platform, data });
    return { ok: true };
  };
}

const intent = {
  targetUid: 'u1', kind: 'task_assigned', title: 'Хлеб', body: 'Иван: назначена задача',
  data: { kind: 'task_assigned', modelId: 't9', domainId: 'd1', actorId: 'u0' },
};
const devices = { dev1: { token: 'tok-1', platform: 'android', provider: 'gms' } };
const base = { 'push_tokens/u1': devices };

test('valid intent: push sent, carrier fields in data', async () => {
  const db = fakeDb(base);
  const log = [];
  const { sent, ok } = await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport(log) });
  assert.deepEqual({ sent, ok }, { sent: 1, ok: true });
  assert.equal(log[0].provider, 'gms');
  assert.equal(log[0].token, 'tok-1');
  assert.equal(log[0].data.title, 'Хлеб');
  assert.equal(log[0].data.modelId, 't9');
});

test('off rule: no send, intent still ok', async () => {
  const db = fakeDb({ ...base, 'notification_rules/u1': { coarse_rules: [{ sourceDomainIds: [], minPriority: 'low', action: 'off' }] } });
  const log = [];
  const { sent } = await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport(log) });
  assert.equal(sent, 0);
  assert.equal(log.length, 0);
});

test('no rule matched: off (mirrors client resolve)', async () => {
  const db = fakeDb({
    ...base,
    'notification_rules/u1': { coarse_rules: [{ sourceDomainIds: ['other'], minPriority: 'low', action: 'off' }] },
  });
  const log = [];
  const { sent } = await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport(log) });
  assert.equal(sent, 0); // домен d1 не упомянут ни в одном правиле - off
  assert.equal(log.length, 0);
});

test('multiple devices: one push each, channel by provider', async () => {
  const db = fakeDb({ 'push_tokens/u1': {
    d1: { token: 'g', platform: 'android', provider: 'gms' },
    d2: { token: 'r', platform: 'android', provider: 'rustore' },
  } });
  const log = [];
  const { sent } = await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport(log) });
  assert.equal(sent, 2);
  assert.deepEqual(log.map((x) => x.provider).sort(), ['gms', 'rustore']);
});

test('legacy device without provider = gms', async () => {
  const db = fakeDb({ 'push_tokens/u1': { d1: { token: 't', platform: 'android' } } });
  const log = [];
  await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport(log) });
  assert.equal(log[0].provider, 'gms');
});

test('malformed intent: ok=false, no reads', async () => {
  const db = fakeDb(base);
  const log = [];
  const { sent, ok } = await handleIntentCreated({ intentId: 'i1', raw: { kind: 'x' }, db, transport: fakeTransport(log) });
  assert.equal(ok, false);
  assert.equal(sent, 0);
  assert.equal(log.length, 0);
});

test('no tokens for uid: ok, nothing sent', async () => {
  const db = fakeDb({});
  const { sent, ok } = await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport([]) });
  assert.deepEqual({ sent, ok }, { sent: 0, ok: true });
});

test('invalid token removed after failed send', async () => {
  const db = fakeDb(base);
  const transport = async () => ({ ok: false, invalidToken: true });
  await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport });
  assert.deepEqual(db.removed, ['push_tokens/u1/dev1']);
});

test('valid send: no token removals', async () => {
  const db = fakeDb(base);
  await handleIntentCreated({ intentId: 'i1', raw: intent, db, transport: fakeTransport([]) });
  assert.deepEqual(db.removed, []);
});
