const test = require('node:test');
const assert = require('node:assert/strict');
const {Timestamp} = require('firebase-admin/firestore');
const {isReconciliationOutput} =
  require('../lib/attendance_reconciliation_policy');

const before = {uid: 'u', studentId: 'S', timeIn: Timestamp.fromMillis(1),
  appliedStatus: null, appliedServicePoints: 0, studentTotalsApplied: false};
const after = {...before, appliedStatus: 'inOnly', attendanceStatus: 'inOnly',
  servicePoints: 0, studentTotalsApplied: true, pointsFinalized: false,
  updatedAt: Timestamp.fromMillis(10)};
test('own reconciliation output skips redundant database reconciliation', () => {
  assert.equal(isReconciliationOutput(before, after, 'inOnly'), true);
});
test('attendance input changes, new documents and force-recalculations still run', () => {
  assert.equal(isReconciliationOutput(undefined, after, 'inOnly'), false);
  assert.equal(isReconciliationOutput(after,
    {...after, updatedAt: Timestamp.fromMillis(20)}, 'inOnly'), false);
  assert.equal(isReconciliationOutput(after,
    {...after, timeOut: Timestamp.fromMillis(20)}, 'present'), false);
  assert.equal(isReconciliationOutput(after,
    {...after, manualStatus: 'excused'}, 'excused'), false);
  assert.equal(isReconciliationOutput(after,
    {...after, uid: 'other', servicePoints: 1, appliedServicePoints: 1},
    'inOnly'), false);
});
