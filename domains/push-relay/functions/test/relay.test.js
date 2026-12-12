// Тесты оркестратора: фейковые db/transport, поведение идемпотентности,
// выбор канала, грубые правила, чистка невалидных токенов.
const test = require('node:test');
const assert = require('node:assert');
const { handleModelWrite } = require('../src/relay');

// Фейковая RTDB: плоская карта путей -> значение.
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

const actor = { name: 'Иван', originatorId: 'u0' };
const base = {
  'models/u0': { name: 'Иван', type: 'User' },
  'models/u1': { name: 'Мария', type: 'User' },
  'models/d1': { type: 'Domain', participantsIds: ['u0', 'u1'], observersIds: [] },
  'models/t1': { type: 'TaskList', parents: { d1: 'Domain' } },
  'push_tokens/u1': { dev1: { token: 'tok-u1', platform: 'android', provider: 'gms' } },
};
const task = (over = {}) => ({
  type: 'Task', title: 'Купить хлеб', executorId: '', isCompleted: false,
  parents: { t1: 'TaskList', d1: 'Domain' }, originatorId: 'u0', ...over,
});

const sent = (log) => log.map((x) => x.data.kind);

test('task created with executor: one FCM push to executor', async () => {
  const db = fakeDb(base);
  const log = [];
  const n = await handleModelWrite({
    modelId: 'task1', before: null, after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(n, 1);
  assert.deepEqual(sent(log), ['task_assigned']);
  assert.equal(log[0].provider, 'gms');
  assert.equal(log[0].data.taskId, 'task1');
  assert.equal(log[0].data.domainId, 'd1');
  assert.equal(log[0].data.actorId, 'u0');
  assert.equal(log[0].data.title, 'Купить хлеб');
  assert.equal(log[0].data.body, 'Иван: назначена задача');
  // Состояние релея записано
  assert.deepEqual(db.store['push_relay/task1'], { executorId: 'u1', isCompleted: false });
});

test('replay of the same state: no duplicate pushes', async () => {
  const db = fakeDb({ ...base, 'push_relay/task1': { executorId: 'u1', isCompleted: false } });
  const log = [];
  const n = await handleModelWrite({
    modelId: 'task1', before: task({ executorId: '' }), after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(n, 0); // before триггера отличается, но state уже обработан
  assert.equal(log.length, 0);
});

test('real reassignment after replay: fires for new executor', async () => {
  const db = fakeDb({ ...base, 'push_relay/task1': { executorId: 'u0', isCompleted: false } });
  const log = [];
  const n = await handleModelWrite({
    modelId: 'task1', before: task({ executorId: 'u0' }), after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(n, 1); // before триггера совпадает с after? нет: state=у0, after=у1
  assert.deepEqual(sent(log), ['task_assigned']);
  assert.equal(log[0].data.executorId === undefined, true);
  assert.equal(db.store['push_relay/task1'].executorId, 'u1');
});

test('completion: pushes to other participants, not actor', async () => {
  const db = fakeDb({ ...base, 'push_relay/task1': { executorId: '', isCompleted: false } });
  const log = [];
  const n = await handleModelWrite({
    modelId: 'task1', before: task(), after: task({ isCompleted: true }),
    db, transport: fakeTransport(log),
  });
  assert.equal(n, 1); // u1 получает, u0 (актор) - нет
  assert.deepEqual(sent(log), ['task_completed']);
  assert.equal(log[0].data.actorId, 'u0');
});

test('rustore provider routes to rustore channel', async () => {
  const db = fakeDb({
    ...base,
    'push_tokens/u1': {
      dev1: { token: 'tok-gms', platform: 'android', provider: 'gms' },
      dev2: { token: 'tok-rs', platform: 'android', provider: 'rustore' },
    },
  });
  const log = [];
  const n = await handleModelWrite({
    modelId: 'task1', before: null, after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(n, 2);
  const providers = log.map((x) => x.provider).sort();
  assert.deepEqual(providers, ['gms', 'rustore']);
});

test('legacy device record without provider = gms', async () => {
  const db = fakeDb({ ...base, 'push_tokens/u1': { dev1: { token: 'tok', platform: 'android' } } });
  const log = [];
  await handleModelWrite({
    modelId: 'task1', before: null, after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(log[0].provider, 'gms');
});

test('off rule suppresses push', async () => {
  const db = fakeDb({
    ...base,
    'notification_rules/u1': { coarse_rules: [{ sourceDomainIds: [], minPriority: 'low', action: 'off' }] },
    'push_tokens/u1': { dev1: { token: 'tok' } },
  });
  const log = [];
  const n = await handleModelWrite({
    modelId: 'task1', before: null, after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(n, 0);
});

test('invalid token removed after failed send', async () => {
  const db = fakeDb({ ...base, 'push_tokens/u1': { dev1: { token: 'dead' } } });
  const log = [];
  const transport = async () => ({ ok: false, invalidToken: true });
  await handleModelWrite({
    modelId: 'task1', before: null, after: task({ executorId: 'u1' }),
    db, transport,
  });
  assert.deepEqual(db.removed, ['push_tokens/u1/dev1']);
  assert.equal(log.length, 0);
});

test('non-task write: nothing happens', async () => {
  const db = fakeDb(base);
  const n = await handleModelWrite({
    modelId: 'd1', before: null, after: { type: 'Domain', participantsIds: [] },
    db, transport: fakeTransport([]),
  });
  assert.equal(n, 0);
  assert.equal(db.store['push_relay/d1'], undefined);
});

test('deletion clears relay state', async () => {
  const db = fakeDb({ 'push_relay/task1': { executorId: 'u1', isCompleted: false } });
  await handleModelWrite({ modelId: 'task1', before: task(), after: null, db, transport: fakeTransport([]) });
  assert.deepEqual(db.removed, ['push_relay/task1']);
});

test('actor without registry entry: falls back to originatorId', async () => {
  const db = fakeDb({ ...base, 'push_relay/task1': undefined }); // нет registries/task1
  delete db.store['push_relay/task1'];
  const log = [];
  await handleModelWrite({
    modelId: 'task1', before: null, after: task({ executorId: 'u1' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(log[0].data.actorId, 'u0');
});

test('unknown actor uid: body falls back to generic text', async () => {
  const db = fakeDb(base);
  const log = [];
  await handleModelWrite({
    modelId: 'task1',
    before: null,
    after: task({ executorId: 'u1', originatorId: 'ghost' }),
    db, transport: fakeTransport(log),
  });
  assert.equal(log[0].data.actorId, 'ghost');
  assert.equal(log[0].data.body, 'Вам назначена задача');
});
