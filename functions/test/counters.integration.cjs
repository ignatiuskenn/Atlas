/* eslint-disable */
// Optional real Firestore emulator verification; never contacts production.
const test = require('node:test');
const assert = require('node:assert/strict');
if (!process.env.FIRESTORE_EMULATOR_HOST) {
  throw new Error('Run this file only through the Firestore emulator.');
}
const {initializeApp} = require('firebase-admin/app');
const {getFirestore, Timestamp} = require('firebase-admin/firestore');
initializeApp({projectId: 'demo-atlas-counters'});
const {reconcileAttendance} = require('../lib/attendance_functions');
const {ensureEventCounters, flushEventCounters} =
  require('../lib/attendance_counters');

test('340 reconciliations, duplicate delivery and sign-out conserve totals',
  {timeout: 300000}, async () => {
    const db = getFirestore();
    const eventId = `counter-test-${Date.now()}`;
    const event = db.collection('events').doc(eventId);
    await event.set({status: 'ongoing', pointsPerSignature: 1,
      noSignOut: false, inOnly: 0, present: 0});
    const students = Array.from({length: 340}, (_, i) => `TEST-${i}`);
    const refs = [];
    for (const id of students) {
      refs.push([db.collection('students').doc(`${eventId}-${id}`),
        {studentId: id, inOnly: 0, present: 0, servicingPoints: 0}]);
      refs.push([event.collection('attendance').doc(id), {
        uid: `${eventId}-${id}`, studentId: id, timeIn: Timestamp.now(),
        timeOut: null, appliedStatus: null, appliedServicePoints: 0,
        studentTotalsApplied: false,
      }]);
    }
    for (let offset = 0; offset < refs.length; offset += 400) {
      const batch = db.batch();
      for (const [ref, data] of refs.slice(offset, offset + 400)) {
        batch.set(ref, data);
      }
      await batch.commit();
    }
    await ensureEventCounters(eventId);
    await Promise.all(students.map((id) => reconcileAttendance(eventId, id)));
    await Promise.all(students.map((id) => reconcileAttendance(eventId, id)));
    await flushEventCounters(eventId);
    let summary = await event.get();
    assert.equal(summary.get('inOnly'), 340);
    assert.equal(summary.get('attendanceCount'), 340);
    const one = event.collection('attendance').doc(students[0]);
    await one.update({timeOut: Timestamp.now()});
    await reconcileAttendance(eventId, students[0]);
    await flushEventCounters(eventId);
    await flushEventCounters(eventId);
    summary = await event.get();
    assert.equal(summary.get('inOnly'), 339);
    assert.equal(summary.get('present'), 1);
    assert.equal(summary.get('attendanceCount'), 340);
    const profiles = await db.getAll(...students.map((id) =>
      db.collection('students').doc(`${eventId}-${id}`)));
    assert.equal(profiles.filter((p) => p.get('inOnly') === 1).length, 339);
    assert.equal(profiles[0].get('present'), 1);
  });
