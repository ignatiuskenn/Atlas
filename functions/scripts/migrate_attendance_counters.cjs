/* eslint-disable */
// Run only during a quiet maintenance period, after deploying all functions.
const {initializeApp, applicationDefault} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
initializeApp({credential: applicationDefault(), projectId: 'atlas-9b49e'});
const {reconcileAttendance} = require('../lib/attendance_functions');
const {ensureEventCounters, replaceCounterBaseline, counterFields} =
  require('../lib/attendance_counters');

async function main() {
  const args = process.argv.slice(2);
  const eventIndex = args.indexOf('--event');
  const eventId = eventIndex >= 0 ? args[eventIndex + 1] : null;
  if (!args.includes('--all') && !eventId) {
    throw new Error('Use --all or --event EVENT_ID; add --apply to write.');
  }
  if (eventId && eventId.includes('/')) throw new Error('Invalid event ID.');
  const db = getFirestore();
  const events = eventId ? [await db.collection('events').doc(eventId).get()] :
    (await db.collection('events').get()).docs;
  for (const event of events) {
    if (!event.exists) throw new Error(`Event missing: ${event.id}`);
    if (event.get('status') === 'deleting') continue;
    const records = await event.ref.collection('attendance').get();
    console.log(`${event.id}: ${records.size} attendance records`);
    if (!args.includes('--apply')) continue;
    await ensureEventCounters(event.id);
    for (const record of records.docs) {
      await reconcileAttendance(event.id, record.id);
    }
    // The applied ledger is authoritative, including records whose earlier
    // callable returned INTERNAL after saving their signature.
    const latest = await event.ref.collection('attendance').get();
    const totals = Object.fromEntries(counterFields.map((key) => [key, 0]));
    for (const record of latest.docs) {
      const status = record.get('appliedStatus');
      if (!counterFields.slice(0, 5).includes(status)) continue;
      totals[status]++;
      totals.attendanceCount++;
      totals.totalServicePoints += Number(
        record.get('appliedServicePoints') ?? 0
      );
    }
    await replaceCounterBaseline(event.ref, totals);
    console.log(`Migrated ${event.id}`, totals);
  }
  console.log(args.includes('--apply') ? 'Migration complete.' :
    'Preview only. No documents were changed.');
}
main().catch((error) => { console.error(error); process.exitCode = 1; });
