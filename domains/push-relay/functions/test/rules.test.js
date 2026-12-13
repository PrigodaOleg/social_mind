const test = require('node:test');
const assert = require('node:assert');
const { shouldNotify } = require('../src/rules');

test('no rules entry: notify (default client behavior)', () => {
  assert.equal(shouldNotify(null, 'd1', 'normal'), true);
  assert.equal(shouldNotify({}, 'd1', 'normal'), true);
});

test('default coarse rule (empty domains, low): notify any event', () => {
  const rules = { coarse_rules: [{ sourceDomainIds: [], minPriority: 'low', action: 'notify' }] };
  assert.equal(shouldNotify(rules, 'd1', 'normal'), true);
});

test('off rule suppresses', () => {
  const rules = { coarse_rules: [{ sourceDomainIds: [], minPriority: 'low', action: 'off' }] };
  assert.equal(shouldNotify(rules, 'd1', 'high'), false);
});

test('first matching rule wins (client resolve semantics)', () => {
  const rules = { coarse_rules: [
    { sourceDomainIds: ['d1'], minPriority: 'low', action: 'off' },
    { sourceDomainIds: [], minPriority: 'low', action: 'notify' },
  ] };
  assert.equal(shouldNotify(rules, 'd1', 'normal'), false);
  assert.equal(shouldNotify(rules, 'other', 'normal'), true);
});

test('sourceDomainIds filter', () => {
  const rules = { coarse_rules: [{ sourceDomainIds: ['d1'], minPriority: 'low', action: 'notify' }] };
  assert.equal(shouldNotify(rules, 'd1', 'normal'), true);
  assert.equal(shouldNotify(rules, 'd2', 'normal'), false);
});

test('minPriority filter', () => {
  const rules = { coarse_rules: [{ sourceDomainIds: [], minPriority: 'high', action: 'notify' }] };
  assert.equal(shouldNotify(rules, 'd1', 'normal'), false);
  assert.equal(shouldNotify(rules, 'd1', 'high'), true);
});

test('legacy rule without action: notify', () => {
  const rules = { coarse_rules: [{ sourceDomainIds: [], minPriority: 'low' }] };
  assert.equal(shouldNotify(rules, 'd1', 'normal'), true);
});

test('rules present but none match: off (mirrors client)', () => {
  const rules = { coarse_rules: [{ sourceDomainIds: ['dX'], minPriority: 'low', action: 'notify' }] };
  assert.equal(shouldNotify(rules, 'd1', 'normal'), false);
});

test('malformed entries tolerated', () => {
  assert.equal(shouldNotify({ coarse_rules: 'junk' }, 'd1', 'normal'), true);
  assert.equal(shouldNotify({ coarse_rules: [{}] }, 'd1', 'normal'), true);
});
