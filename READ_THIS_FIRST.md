# ATLAS attendance contention fix

Full replacement source files are included, not snippets. Apply only the files
listed below to your current project. Other files in this archive are the
unchanged uploaded source, provided for context.

## Files to copy

Replace:
- functions/src/attendance_functions.ts
- functions/src/event_functions.ts
- functions/src/delete_student.ts
- functions/src/admin_event_management.ts
- functions/package.json (only its test script changed)

Add:
- functions/src/attendance_counters.ts
- functions/scripts/migrate_attendance_counters.cjs
- functions/test/attendance_counters.test.cjs
- functions/test/counters.integration.cjs

index.ts and process_offline_attendance.ts need no changes. The existing index
already exports the updated functions. Offline processing writes attendance and
therefore uses the same reconciliation trigger. No Dart files, rules, or indexes
were changed for this fix. Do not replace your .env files or credentials.

## What changes

The online callable confirms success after the attendance transaction commits.
It saves attendanceStatus immediately, but no longer waits for student/event
counter reconciliation. The durable attendance trigger processes totals with
retries enabled. Duplicate trigger delivery is protected by appliedStatus and
appliedServicePoints in the same transaction as the student totals and shard.
The transaction no longer writes the shared event counter document.

Event totals consist of the historical baseline plus signed deltas distributed
across 64 documents in attendanceCounterShards. Counts, service points and the
attendanceCount are projected back into the same fields your pages already
read. The existing startScheduledEvents job refreshes only dirty events once
per minute. It acknowledges pending shard updates atomically with projection,
so updates arriving during projection are not silently lost.

The nominal event-summary delay is up to about one minute, plus processing
and retry time. It is NOT an exact one-minute guarantee. Student totals also
update asynchronously after online attendance. Closing an event explicitly
reconciles its records and projects its summary before reporting completion.
Admin overrides and accepted excuse letters still await reconciliation.

Student deletion subtracts applied counts and applied service points, rather
than subtracting a status that may not have been applied yet. Event deletion
also removes its counter shards. Rebuild functions reset their counter baseline.
Global rebuilds and migration are maintenance operations: do not run them while
students are submitting, admins are editing attendance, or offline requests are
being processed.

## Install and validate (Windows Command Prompt)

Copy the files above into C:\Capstone\atlas first. Choose a quiet period and
pause attendance submissions and attendance edits until deployment and migration
are complete. Do not test against real student records.

```bat
cd /d C:\Capstone\atlas\functions
npm ci
npm run lint
npm run build
npm test
```

All three checks must pass before deployment.

## Deploy in batches

Do not resume submissions between these batches. Both the old and new code
write event totals differently, so mixed versions must not handle attendance.
When Firebase asks about enabling retries for syncAttendanceTotals, answer Y:
its applied-field transaction makes repeated processing safe.

```bat
cd /d C:\Capstone\atlas
set FUNCTIONS_DISCOVERY_TIMEOUT=120
firebase deploy --only functions:recordStudentAttendance,functions:syncAttendanceTotals --project atlas-9b49e
firebase deploy --only functions:updateAttendanceStatus,functions:reviewExcuseLetter --project atlas-9b49e
firebase deploy --only functions:closeEvent,functions:rebuildEventAttendanceCounts --project atlas-9b49e
firebase deploy --only functions:rebuildAllAttendanceTotals,functions:deleteStudentAccount --project atlas-9b49e
firebase deploy --only functions:deleteEvent,functions:startScheduledEvents --project atlas-9b49e
```

There is no new exported function and no additional Scheduler job. Keep the
existing Scheduler job enabled. If any batch fails, finish that batch before
migration or testing. Batching is not a guarantee against CPU-quota errors.

## Migrate existing data once, during the same quiet period

Your Application Default Credentials already worked in the previous test.
This script uses those credentials. It does not require your Firebase API key.
The first command previews the events and record counts without writing:

```bat
cd /d C:\Capstone\atlas\functions
node scripts\migrate_attendance_counters.cjs --all
node scripts\migrate_attendance_counters.cjs --all --apply
```

Wait for "Migration complete." before resuming use. The script preserves
sign-in/out timestamps, manual statuses and historical records. It reconciles
saved records whose old call may have returned INTERNAL and rebuilds event
baselines from the applied ledger. It can be rerun after an interruption;
already-applied attendance does not increment totals a second time. It reads
and writes existing data, so this one-time maintenance is billable usage.

For only a dedicated test event, use its actual ID (replace TEST_EVENT_ID):

```bat
node scripts\migrate_attendance_counters.cjs --event TEST_EVENT_ID
node scripts\migrate_attendance_counters.cjs --event TEST_EVENT_ID --apply
```

Do not simply restore the old functions after migration: they would update event
fields without updating the shard ledger. A rollback needs a quiet maintenance
period and coordinated conversion/rebuild of totals.

## Verify with the app before another surge

1. Sign in once on a dedicated test event. Expect a successful response and one
   timestamp, even if the summary has not refreshed yet.
2. Within the next scheduler tick, check student In Only = 1 and event In Only =
   1. Check functions logs if totals remain stale for several minutes.
3. Repeat the same signature. Expect duplicate-sign-in rejection and no extra
   record or counter increment.
4. Open sign-out and sign out. Expect Present = 1, In Only = 0 after projection.
5. Test an accepted excuse, an admin status override and an offline request.
   Compare student/event totals and service points. Test closure in the emulator
   or an isolated dataset: your closeEvent function creates absent records for
   ALL active students, so closing a production load-test event can affect real
   students. A test event ID alone does not isolate the closure roster.
6. Delete a dedicated test student. The next projection must subtract the
   applied status, attendance count and applied service points.
7. Only after these pass, repeat the existing dedicated-account 20, 100, then
   340 load test. Use a fresh event for each run. Do not rerun a submitted event.

The load-test runner originally waits only 60 seconds for totals. Change:

```js
const deadline = Date.now() + 60000;
```

to:

```js
const deadline = Date.now() + 180000;
```

Also change its progress text to "Waiting up to 180 seconds for totals...".
Keep the same record/student/event checks. This extra verification time does
not change the attendance HTTP request timeout. Never rerun simply because
verification timed out; inspect actual records first.

Inspect deployed logs:

```bat
cd /d C:\Capstone\atlas
firebase functions:log --only recordStudentAttendance,syncAttendanceTotals,startScheduledEvents --project atlas-9b49e
```

## Indexes and rules

The new queries use a single equality filter on a top-level collection:
attendanceCounterShards.pending or attendanceCounterShards.eventId. Default
single-field indexes support them; no new composite index is needed. Do not
add client access to attendanceCounterShards. The uploaded Firestore rules
already deny unmatched paths, and Admin SDK functions bypass client rules.
No rules/index deployment is required specifically for this counter fix.
If you also need to deploy your existing index file from prior work, run:

```bat
firebase deploy --only firestore:indexes --project atlas-9b49e
```

## Validation completed here

- TypeScript compilation: passed.
- ESLint, including the 80-character limit: passed.
- 13 automated tests: passed (6 counter tests and 7 existing optimization tests).
- Live cloud deployment and a live 340-user rerun: not performed here.
- Optional Firestore-emulator integration test: supplied, not executed here.

The emulator test checks 340 reconciliations, duplicate delivery, and transition
from In Only to Present. To run locally, with Java and Firebase CLI installed:

```bat
cd /d C:\Capstone\atlas\functions
npm run build
cd /d C:\Capstone\atlas
firebase emulators:exec --only firestore --project demo-atlas-counters "node --test functions/test/counters.integration.cjs"
```

The test refuses to run without FIRESTORE_EMULATOR_HOST, preventing accidental
production execution. The demo project identifier does not require creating
another real Google Cloud project.

## Cost and limits

This targets the measured shared-document transaction contention, not a proven
CPU-quota shortage. It should reduce retries and foreground latency; it does
not guarantee that every category of Firebase usage decreases.

Each applied change writes attendance, student totals and one counter shard.
Projection adds acknowledgement writes for dirty shards and, when changed, one
event summary write. The scheduler adds one dirty-query read per existing
minute tick; it does not scan every historical event when idle. A changed event
requires reading its populated shards (at most 64) for projection. Trigger
invocations still occur for derived attendance writes, but the existing output
guard skips their reconciliation work. The scheduler reuses an existing job,
rather than adding 43,200 monthly scheduled invocations.

64 shards is a starting configuration, not a throughput guarantee. Verify the
live test results, transaction errors, latency and regional CPU allocation.
Do not change shardCount on a deployed system without a coordinated migration.
