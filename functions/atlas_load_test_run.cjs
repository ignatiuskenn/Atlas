/* eslint-disable */
const {performance} = require('node:perf_hooks');
const {Timestamp} = require('firebase-admin/firestore');
const {fs, projectId, manifestPath, fields, connect, saveJson, readManifest,
  owned, reportPath, shardId, delay, mapLimit} =
  require('./atlas_load_test_common.cjs');
const signatureEndpoint =
  `https://asia-southeast1-${projectId}.cloudfunctions.net/recordStudentAttendance`;

async function login(account, apiKey) {
  for (let attempt = 1; attempt <= 4; attempt++) {
    let response, data;
    try {
      response = await fetch('https://identitytoolkit.googleapis.com/v1/' +
        'accounts:signInWithPassword?key=' + encodeURIComponent(apiKey), {
        method: 'POST', headers: {'Content-Type': 'application/json'},
        body: JSON.stringify({email: account.email, password: account.password,
          returnSecureToken: true}), signal: AbortSignal.timeout(60000),
      });
      data = await response.json();
    } catch {
      if (attempt === 4) throw new Error(`Login timed out/failed for ${account.studentId}. No surge started.`);
      await delay(1500 * attempt);
      continue;
    }
    if (response.ok && data.localId === account.uid && data.idToken) {
      return {uid: account.uid, studentId: account.studentId, token: data.idToken};
    }
    const transient = response.status === 429 || response.status >= 500;
    if (!transient || attempt === 4) {
      throw new Error(`Login failed for ${account.studentId}: ` +
        (data.error?.message || 'unexpected response'));
    }
    await delay(1500 * attempt);
  }
}

async function checkEvent(db, manifest, fresh) {
  const ref = db.collection('events').doc(manifest.eventId);
  const event = await ref.get();
  if (!owned(event, manifest.runId) || event.get('status') !== 'ongoing' ||
      event.get('attendancePhase') !== 'signInOpen' ||
      event.get('attendanceCounterVersion') !== 1 ||
      fields.some((field) => event.get('attendanceCounterBase')?.[field] !== 0)) {
    throw new Error('The event is not a matching, initialized test event.');
  }
  if (fresh) {
    const attendance = await ref.collection('attendance').limit(1).get();
    const shards = await db.collection('attendanceCounterShards')
      .where('eventId', '==', manifest.eventId).limit(1).get();
    if (!attendance.empty || !shards.empty ||
        fields.some((field) => event.get(field) !== 0)) {
      throw new Error('This event has already been used. Do not submit again.');
    }
  }
  return ref;
}

async function verify(db, manifest, eventRef) {
  const [records, summary, profiles, shards] = await Promise.all([
    eventRef.collection('attendance').get(), eventRef.get(),
    db.getAll(...manifest.accounts.map((a) => db.collection('students').doc(a.uid))),
    db.collection('attendanceCounterShards').where('eventId', '==', manifest.eventId).get(),
  ]);
  const byId = new Map(records.docs.map((doc) => [doc.id, doc]));
  const correctRecords = manifest.accounts.filter((account) => {
    const doc = byId.get(account.studentId);
    return doc?.get('uid') === account.uid && doc?.get('attendanceStatus') === 'inOnly' &&
      doc?.get('timeIn') instanceof Timestamp && doc?.get('timeOut') == null &&
      doc?.get('studentTotalsApplied') === true && doc?.get('appliedStatus') === 'inOnly' &&
      doc?.get('appliedServicePoints') === 0 && doc?.get('servicePoints') === 0;
  }).length;
  const correctProfiles = profiles.filter((doc) => owned(doc, manifest.runId) &&
    doc.get('inOnly') === 1 && doc.get('servicingPoints') === 0 &&
    ['present', 'absent', 'outOnly', 'excused'].every((f) => doc.get(f) === 0)).length;
  const expectedShards = new Set(manifest.accounts.map((a) => shardId(manifest.eventId, a.studentId)));
  const shardTotals = Object.fromEntries(fields.map((field) => [field,
    shards.docs.reduce((total, doc) => total + Number(doc.get(field) ?? 0), 0)]));
  const ledgerCorrect = shards.size > 0 && shards.size <= 64 &&
    shards.docs.every((doc) => expectedShards.has(doc.id)) &&
    fields.every((field) => shardTotals[field] ===
      (field === 'inOnly' || field === 'attendanceCount' ? manifest.count : 0));
  const eventCorrect = fields.every((field) => summary.get(field) ===
    (field === 'inOnly' || field === 'attendanceCount' ? manifest.count : 0));
  return {attendanceRecords: records.size, correctRecords,
    correctStudentProfiles: correctProfiles, eventInOnly: summary.get('inOnly') ?? null,
    eventAttendanceCount: summary.get('attendanceCount') ?? null,
    populatedShards: shards.size, ledgerCorrect, shardTotals,
    pendingShards: shards.docs.filter((doc) => doc.get('pending') === true).length,
    passed: owned(summary, manifest.runId) && records.size === manifest.count &&
      correctRecords === manifest.count && correctProfiles === manifest.count &&
      ledgerCorrect && eventCorrect};
}

async function waitForVerification(db, manifest, eventRef) {
  console.log('Waiting up to 180 seconds for the existing scheduler to refresh totals...');
  const deadline = Date.now() + 180000;
  let checkedAtFullCount = false;
  while (true) {
    const summary = await eventRef.get();
    if (!owned(summary, manifest.runId)) throw new Error('Test event disappeared or changed owner.');
    const atFullCount = summary.get('inOnly') === manifest.count;
    if ((atFullCount && !checkedAtFullCount) || Date.now() >= deadline) {
      const result = await verify(db, manifest, eventRef);
      if (result.passed || Date.now() >= deadline) return result;
      checkedAtFullCount = true;
    }
    await delay(Math.min(10000, Math.max(1, deadline - Date.now())));
  }
}

function percentile(sorted, fraction) {
  return sorted[Math.max(0, Math.ceil(sorted.length * fraction) - 1)];
}

async function main() {
  const manifest = readManifest();
  if (manifest.cleanupComplete || manifest.cleanupStartedAt) {
    throw new Error('This run is being cleaned or was cleaned. Create a fresh setup.');
  }
  const file = reportPath(manifest);
  const verifyOnly = process.argv.includes('--verify-only');
  if (!verifyOnly && fs.existsSync(file)) {
    throw new Error('A report already exists. Use --verify-only; do not repeat the surge.');
  }
  const {db} = connect();
  const eventRef = await checkEvent(db, manifest, !verifyOnly);
  let report;
  if (verifyOnly) {
    if (!fs.existsSync(file)) throw new Error('No report exists for verification-only mode.');
    report = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (report.runId !== manifest.runId || report.eventId !== manifest.eventId ||
        report.projectId !== projectId) throw new Error('Report identity mismatch.');
  } else {
    const apiKey = process.env.ATLAS_LOAD_TEST_API_KEY;
    if (!apiKey) throw new Error('Set ATLAS_LOAD_TEST_API_KEY first.');
    console.log('Checking test-account ownership...');
    // Reads are chunked; the attendance surge itself is not chunked.
    for (let offset = 0; offset < manifest.accounts.length; offset += 50) {
      const chunk = manifest.accounts.slice(offset, offset + 50);
      const docs = await db.getAll(...chunk.flatMap((a) => [
        db.collection('students').doc(a.uid), db.collection('users').doc(a.uid),
        db.collection('student_ids').doc(a.studentId),
      ]));
      chunk.forEach((a, i) => {
        const [student, user, mapping] = docs.slice(i * 3, i * 3 + 3);
        if (![student, user, mapping].every((doc) => owned(doc, manifest.runId)) ||
            student.get('studentId') !== a.studentId || user.get('role') !== 'student' ||
            user.get('isActive') !== true || mapping.get('uid') !== a.uid ||
            ['present', 'absent', 'excused', 'inOnly', 'outOnly', 'servicingPoints']
              .some((f) => student.get(f) !== 0)) {
          throw new Error('Test account ownership or initial totals are invalid.');
        }
      });
    }
    console.log('Preparing Authentication sessions (5 logins at a time)...');
    let loggedIn = 0;
    const sessions = await mapLimit(manifest.accounts, 5, async (account) => {
      const session = await login(account, apiKey);
      loggedIn++;
      if (loggedIn % 10 === 0 || loggedIn === manifest.count) {
        console.log(`Signed in ${loggedIn}/${manifest.count}`);
      }
      return session;
    });
    await checkEvent(db, manifest, true);
    report = {projectId, runId: manifest.runId, eventId: manifest.eventId,
      count: manifest.count, state: 'sending', startedAt: new Date().toISOString(),
      endpoint: signatureEndpoint, results: []};
    // Exclusive creation prevents two terminal sessions from starting one run.
    fs.writeFileSync(file, JSON.stringify(report, null, 2), {flag: 'wx'});
    console.log(`Dispatching ${manifest.count} attendance requests in one burst...`);
    const start = performance.now();
    const results = await Promise.all(sessions.map(async (session) => {
      const requestStart = performance.now();
      let status = 0, headersMilliseconds = null;
      let result;
      try {
        const response = await fetch(signatureEndpoint, {
          method: 'POST', headers: {'Content-Type': 'application/json',
            Authorization: `Bearer ${session.token}`},
          body: JSON.stringify({data: {eventId: manifest.eventId, action: 'signIn'}}),
          signal: AbortSignal.timeout(150000),
        });
        status = response.status;
        headersMilliseconds = Math.round(performance.now() - requestStart);
        const text = await response.text();
        let body = {};
        try { body = JSON.parse(text); } catch {}
        const data = body.result ?? body.data;
        const success = response.ok && data?.success === true &&
          data?.studentId === session.studentId && data?.eventId === manifest.eventId;
        result = {studentId: session.studentId, success, httpStatus: status,
          headersMilliseconds, milliseconds: Math.round(performance.now() - requestStart),
          error: success ? '' : body.error?.message || 'Unconfirmed response'};
            } catch (error) {
        const cause = error.cause;

        result = {
          studentId: session.studentId,
          success: false,
          httpStatus: status,
          headersMilliseconds,
          milliseconds: Math.round(
            performance.now() - requestStart
          ),
          error: error.name === 'TimeoutError' ?
            'Attendance HTTP timeout' :
            'Attendance transport failed: ' + error.message,
          networkError: {
            name: error.name ?? '',
            code: error.code ?? '',
            causeName: cause?.name ?? '',
            causeCode: cause?.code ?? '',
            causeMessage: cause?.message ?? '',
            nestedErrors: Array.isArray(cause?.errors) ?
              cause.errors.map((item) => ({
                code: item.code ?? '',
                message: item.message ?? '',
              })) : [],
          },
        };
      }
      report.results.push(result);
      saveJson(file, report); // Preserve completed responses if the process stops.
      if (report.results.length % 25 === 0 || report.results.length === manifest.count) {
        console.log(`Responses received: ${report.results.length}/${manifest.count}`);
      }
      return result;
    }));
    const durations = results.map((r) => r.milliseconds).sort((a, b) => a - b);
    Object.assign(report, {state: 'requests-completed', results,
      requestsCompletedAt: new Date().toISOString(),
      totalMilliseconds: Math.round(performance.now() - start),
      successful: results.filter((r) => r.success).length,
      failed: results.filter((r) => !r.success).length,
      medianMilliseconds: percentile(durations, .5),
      p95Milliseconds: percentile(durations, .95),
      maximumMilliseconds: durations[durations.length - 1]});
    saveJson(file, report);
    console.log(`Successful: ${report.successful}/${manifest.count}; failed/unconfirmed: ${report.failed}`);
    console.log(`Median: ${report.medianMilliseconds} ms; p95: ${report.p95Milliseconds} ms; slowest: ${report.maximumMilliseconds} ms`);
    const failures = results.filter((r) => !r.success);
    if (failures.length) console.table(failures);
  }
  const verification = await waitForVerification(db, manifest, eventRef);
  report.state = 'finished';
  report.completedAt = new Date().toISOString();
  report.verification = verification;
  report.successful = report.results.filter((r) => r.success).length;
  report.failed = report.results.filter((r) => !r.success).length;
  report.testPassed = report.successful === manifest.count && verification.passed;
  saveJson(file, report);
  console.log(verification.passed ? 'Database verification PASSED.' :
    'Database verification did not pass. Do not resubmit this event.');
  console.table({...verification, shardTotals: JSON.stringify(verification.shardTotals)});
  console.log('Overall test:', report.testPassed ? 'PASSED' : 'NOT PASSED');
  console.log('Report saved:', file);
  if (!report.testPassed) process.exitCode = 1;
}
main().catch((error) => {
  console.error(error.message);
  console.error('Keep the manifest/report. Attendance submissions are never automatically retried.');
  process.exitCode = 1;
});
