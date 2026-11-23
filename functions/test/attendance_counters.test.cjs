/* eslint-disable */
const test = require('node:test');
const assert = require('node:assert/strict');
const {initializeApp, getApps} = require('firebase-admin/app');
if (!getApps().length) initializeApp({projectId: 'counter-tests'});
const {sumCounters, shardId, shardCount, writeCounterDelta} =
  require('../lib/attendance_counters');

test('340 students spread across bounded deterministic event shards', () => {
  const shards = new Set();
  for (let i = 0; i < 340; i++) shards.add(shardId('event', `LOAD-${i}`));
  assert.ok(shards.size > 50 && shards.size <= shardCount);
  assert.equal(shardId('event', ' ab-1 '), shardId('event', 'AB-1'));
  assert.notEqual(shardId('other', 'AB-1'), shardId('event', 'AB-1'));
});
test('historical baseline plus signed deltas handles transitions and deletion', () => {
  const result = sumCounters({inOnly: 340, attendanceCount: 340,
    totalServicePoints: 20}, [{inOnly: -340, present: 340},
    {present: -1, attendanceCount: -1, totalServicePoints: -4}]);
  assert.equal(result.inOnly, 0);
  assert.equal(result.present, 339);
  assert.equal(result.attendanceCount, 339);
  assert.equal(result.totalServicePoints, 16);
});
test('negative deltas are added before clamping the final result', () => {
  assert.equal(sumCounters({}, [{present: -2}, {present: 3}]).present, 1);
  assert.equal(sumCounters({}, [{present: -2}]).present, 0);
});
test('unchanged reconciliation has no shard write', () => {
  let writes = 0;
  writeCounterDelta({set() { writes++; }}, 'event', 'student', {present: 0});
  assert.equal(writes, 0);
});
test('counter delta uses one blind atomic write and a durable pending flag', () => {
  const writes = [];
  const tx = {set(ref, data, options) {writes.push({ref, data, options});}};
  writeCounterDelta(tx, 'event', 'student', {inOnly: -1, present: 1});
  assert.equal(writes.length, 1);
  assert.equal(writes[0].ref.parent.id, 'attendanceCounterShards');
  assert.equal(writes[0].data.pending, true);
  assert.equal(writes[0].data.eventId, 'event');
  assert.deepEqual(writes[0].options, {merge: true});
  assert.equal(writes[0].data.inOnly.operand, -1);
  assert.equal(writes[0].data.present.operand, 1);
});
test('reject unexpected counter fields', () => {
  assert.throws(() => writeCounterDelta({set() {}}, 'event', 'student',
    {pointsPerSignature: 1}), /Unknown counter/);
});
