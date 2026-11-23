/* eslint-disable */
const {
  fs,
  path,
  manifestPath,
  connect,
  saveJson,
  readManifest,
  owned,
  reportPath,
  shardId,
  mapLimit,
} = require('./atlas_load_test_common.cjs');

async function main() {
  const args = process.argv.slice(2);
  const index = args.indexOf('--manifest');
  const file = index >= 0
    ? path.resolve(args[index + 1] || '')
    : manifestPath;
  const manifest = readManifest(file, false);
  const apply = args.includes('--apply');

  if (manifest.cleanupComplete) {
    console.log('This manifest is already marked cleaned.');
    return;
  }

  const reportFile = reportPath(manifest);
  if (apply && fs.existsSync(reportFile)) {
    const report = JSON.parse(fs.readFileSync(reportFile, 'utf8'));
    const age = Date.now() -
      Date.parse(report.requestsCompletedAt || report.startedAt);

    if (
      report.state !== 'finished' &&
      (!Number.isFinite(age) || age < 600000)
    ) {
      throw new Error(
        'Run may still be active. Stop the runner and wait 10 minutes before cleanup.'
      );
    }
  }

  const {db, auth} = connect();
  const eventRef = db.collection('events').doc(manifest.eventId);
  const event = await eventRef.get();

  if (event.exists && !owned(event, manifest.runId)) {
    throw new Error('Event ownership mismatch. Nothing will be deleted.');
  }

  const accountsById = new Map(
    manifest.accounts.map((account) => [account.studentId, account])
  );
  const allowedShards = new Set(
    manifest.accounts.map((account) =>
      shardId(manifest.eventId, account.studentId)
    )
  );

  function checkRecords(records) {
    for (const doc of records.docs) {
      const account = accountsById.get(doc.id);

      if (
        !account ||
        doc.get('uid') !== account.uid ||
        (doc.get('studentId') != null &&
          doc.get('studentId') !== account.studentId)
      ) {
        throw new Error(
          'Event contains attendance outside this test manifest. Cleanup stopped.'
        );
      }
    }
  }

  const records = await eventRef.collection('attendance').get();
  checkRecords(records);

  const shards = await db.collection('attendanceCounterShards')
    .where('eventId', '==', manifest.eventId)
    .get();

  if (shards.docs.some((doc) => !allowedShards.has(doc.id))) {
    throw new Error(
      'Counter shard ownership mismatch. Cleanup stopped.'
    );
  }

  const profileRefs = [];
  for (const account of manifest.accounts) {
    profileRefs.push(
      db.collection('students').doc(account.uid),
      db.collection('users').doc(account.uid),
      db.collection('student_ids').doc(account.studentId)
    );
  }

  const documents = [];
  for (let offset = 0; offset < profileRefs.length; offset += 150) {
    documents.push(
      ...await db.getAll(...profileRefs.slice(offset, offset + 150))
    );
  }

  documents.forEach((doc, index) => {
    const account = manifest.accounts[Math.floor(index / 3)];

    if (
      doc.exists &&
      (!owned(doc, manifest.runId) || doc.get('uid') !== account.uid)
    ) {
      throw new Error(
        'Profile/mapping ownership mismatch. Nothing will be deleted.'
      );
    }
  });

  const authUsers = await mapLimit(manifest.accounts, 5, async (account) => {
    try {
      const user = await auth.getUser(account.uid);

      if (user.email !== account.email) {
        throw new Error('Authentication ownership mismatch.');
      }

      return user;
    } catch (error) {
      if (error.code === 'auth/user-not-found') {
        return null;
      }

      throw error;
    }
  });

  const existingAuthUsers = authUsers.filter(Boolean);

  console.log('Validated test run:', manifest.runId);
  console.log('Test Authentication users:', existingAuthUsers.length);
  console.log(
    'Existing marked profile/mapping documents:',
    documents.filter((doc) => doc.exists).length
  );
  console.log(
    'Test attendance records:',
    records.size,
    'counter shards:',
    shards.size
  );

  if (!apply) {
    console.log(
      'Preview only. Nothing deleted. Add --apply to remove this validated test run.'
    );
    return;
  }

  manifest.cleanupStartedAt ||= new Date().toISOString();
  saveJson(file, manifest);

  // Check attendance immediately before freezing the completed test event.
  console.log('Step 1/5: Rechecking attendance...');
  const latestAttendance = await eventRef.collection('attendance').get();
  checkRecords(latestAttendance);

  // Keep the transaction limited to the event document.
  console.log('Step 2/5: Freezing the test event...');
  await db.runTransaction(async (transaction) => {
    const current = await transaction.get(eventRef);

    if (current.exists && !owned(current, manifest.runId)) {
      throw new Error('Event ownership changed.');
    }

    if (current.exists) {
      transaction.update(eventRef, {
        status: 'deleting',
        attendancePhase: 'closed',
      });
    }
  });
  console.log('Event frozen.');

  console.log(
    `Step 3/5: Disabling ${existingAuthUsers.length} test Auth users...`
  );
  await mapLimit(existingAuthUsers, 5, async (user) => {
    await auth.updateUser(user.uid, {disabled: true});
    await auth.revokeRefreshTokens(user.uid);
  });
  console.log('Test Auth users disabled.');

  console.log('Step 4/5: Deleting the test event...');
  await db.recursiveDelete(eventRef);
  console.log('Test event deleted.');

  console.log('Checking for remaining test counter shards...');
  const latestShards = await db.collection('attendanceCounterShards')
    .where('eventId', '==', manifest.eventId)
    .get();

  if (latestShards.docs.some((doc) => !allowedShards.has(doc.id))) {
    throw new Error(
      'Unexpected shard appeared; stopped before deleting it.'
    );
  }

  const deleteRefs = [
    ...latestShards.docs.map((doc) => doc.ref),
    ...profileRefs,
  ];

  console.log(
    `Deleting ${deleteRefs.length} Firestore documents in batches...`
  );

  for (let offset = 0; offset < deleteRefs.length; offset += 100) {
    const batch = db.batch();
    const chunk = deleteRefs.slice(offset, offset + 100);

    for (const ref of chunk) {
      batch.delete(ref);
    }

    await batch.commit();
    console.log(
      `Deleted batch ${Math.floor(offset / 100) + 1}: ${chunk.length} documents.`
    );
  }

  const uids = existingAuthUsers.map((user) => user.uid);

  if (uids.length) {
    console.log(`Step 5/5: Deleting ${uids.length} test Auth users...`);
    const result = await auth.deleteUsers(uids);

    if (result.failureCount) {
      throw new Error(
        `Some test Auth users were not deleted: ${result.failureCount} failure(s). Rerun cleanup.`
      );
    }
  }

  manifest.cleanupComplete = true;
  manifest.cleanedAt = new Date().toISOString();
  saveJson(file, manifest);

  console.log(
    'Cleanup complete. Manifest and results were preserved locally.'
  );
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});