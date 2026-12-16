// Контракт адаптера Firebase (index.js): то, что видно только на деплое.
//
// Прод 14.12.2026: первый деплой ушел с пустым secretEnvironmentVariables -
// одного defineSecret мало, секрет должен быть явно в опции secrets функции
// («A function can only access a secret if you include the secret in the
// function's dependency array»). На эмуляторе это не ловилось: dry-run
// transport токен не читает. Здесь проверяем манифест функции, который SDK
// отдает CLI при деплое (__endpoint).
const test = require('node:test');
const assert = require('node:assert/strict');

const mod = require('../index');
const endpoint = mod.pushRelay.__endpoint;

test('pushRelay: секрет RuStore привязан к функции (dependency-массив)', () => {
  const secrets = (endpoint.secretEnvironmentVariables || []).map((s) => s.key);
  assert.deepEqual(secrets, ['RUSTORE_SERVICE_TOKEN']);
});

test('pushRelay: потолок масштабирования 5, без резерва инстансов', () => {
  assert.equal(endpoint.maxInstances, 5);
  // minInstances - ResetValue (дефолт 0): резерва («прогретых») инстансов нет
  assert.ok(!(endpoint.minInstances > 0), `minInstances must stay 0, got ${endpoint.minInstances}`);
  // retry не включаем: упавшая доставка пуша не должна гоняться повторно
  assert.equal(endpoint.eventTrigger.retry, false);
});

test('pushRelay: триггер on-create по push_intents в регионе базы', () => {
  assert.equal(endpoint.platform, 'gcfv2');
  assert.equal(endpoint.eventTrigger.eventType, 'google.firebase.database.ref.v1.created');
  assert.equal(endpoint.eventTrigger.eventFilterPathPatterns.ref, 'push_intents/{intentId}');
  assert.deepEqual(endpoint.region, [process.env.PUSH_RELAY_REGION || 'europe-west1']);
});
