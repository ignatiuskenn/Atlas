/* eslint-disable */
const {Timestamp} = require('firebase-admin/firestore');
const {fs, path, crypto, projectId, manifestPath, fields, connect, saveJson,
  identity, readManifest, owned} = require('./atlas_load_test_common.cjs');

async function main() {
  const args = process.argv.slice(2);
  const index = args.indexOf('--count');
  const count = index >= 0 ? Number(args[index + 1]) : 340;
  if (!Number.isInteger(count) || count < 1 || count > 340) {
    throw new Error('--count must be between 1 and 340.');
  }
  let manifest;
  if (args.includes('--resume')) {
    manifest = readManifest(manifestPath, false);
    if (manifest.setupComplete || manifest.cleanupComplete) {
      throw new Error('This setup is already complete or cleaned. Start a new setup.');
    }
  } else {
    if (fs.existsSync(manifestPath)) {
      const previous = readManifest(manifestPath, false);
      if (!previous.setupComplete && !previous.cleanupComplete) {
        throw new Error('Incomplete setup exists. Use --resume or clean up that run first.');
      }
      const archived = path.join(__dirname,
        `atlas-load-test-manifest-${previous.runId}.json`);
      if (fs.existsSync(archived)) throw new Error('Manifest archive already exists.');
      fs.renameSync(manifestPath, archived);
      console.log('Previous manifest preserved:', path.basename(archived));
    }
    const runId = crypto.randomUUID();
    manifest = {projectId, runId, eventId: `atlasload_${runId}_event`, count,
      accounts: [], setupComplete: false, createdAt: new Date().toISOString()};
    saveJson(manifestPath, manifest);
  }
  const {db, auth} = connect();
  const marker = {loadTest: true, loadTestRunId: manifest.runId};
  for (let i = 0; i < manifest.count; i++) {
    let account = manifest.accounts[i];
    if (!account) {
      account = {...identity(manifest.runId, i + 1),
        password: crypto.randomBytes(24).toString('hex'), setupComplete: false};
      manifest.accounts.push(account);
      saveJson(manifestPath, manifest); // Save before the first remote mutation.
    }
    let authUser;
    try { authUser = await auth.getUser(account.uid); }
    catch (error) {
      if (error.code !== 'auth/user-not-found') throw error;
      authUser = await auth.createUser({uid: account.uid, email: account.email,
        password: account.password, displayName: `ATLAS TEST ${i + 1}`});
    }
    if (authUser.email !== account.email || authUser.disabled) {
      throw new Error('Existing Authentication identity does not match the test.');
    }
    const totals = {present: 0, absent: 0, excused: 0, inOnly: 0,
      outOnly: 0, servicingPoints: 0};
    const entries = [
      [db.collection('users').doc(account.uid), {...marker, uid: account.uid,
        accountId: account.studentId, role: 'student', isActive: true,
        displayName: `ATLAS TEST ${i + 1}`}],
      [db.collection('students').doc(account.uid), {...marker, uid: account.uid,
        studentId: account.studentId, firstName: 'ATLAS TEST', middleName: '',
        lastName: String(i + 1), yearLevel: 1, section: 'TEST',
        isActive: true, ...totals}],
      [db.collection('student_ids').doc(account.studentId), {...marker,
        uid: account.uid, studentId: account.studentId}],
    ];
    await db.runTransaction(async (tx) => {
      const snapshots = await tx.getAll(...entries.map(([ref]) => ref));
      for (let n = 0; n < entries.length; n++) {
        const [ref, data] = entries[n];
        const old = snapshots[n];
        if (old.exists && (!owned(old, manifest.runId) ||
            old.get('uid') !== account.uid)) {
          throw new Error('An existing document is not owned by this test.');
        }
        if (!old.exists) tx.create(ref, {...data, createdAt: Timestamp.now()});
      }
    });
    account.setupComplete = true;
    saveJson(manifestPath, manifest);
    console.log(`Created/checked test student ${i + 1}/${manifest.count}`);
  }
  const eventRef = db.collection('events').doc(manifest.eventId);
  const now = Timestamp.now();
  const zero = Object.fromEntries(fields.map((field) => [field, 0]));
  await db.runTransaction(async (tx) => {
    const old = await tx.get(eventRef);
    if (old.exists) {
      if (!owned(old, manifest.runId) || old.get('status') !== 'ongoing' ||
          old.get('attendancePhase') !== 'signInOpen') {
        throw new Error('Existing event does not match this setup.');
      }
      return;
    }
    // Direct creation does not use the notification-sending start/create calls.
    tx.create(eventRef, {...marker,
      eventName: `ATLAS LOAD TEST ${manifest.count} - DO NOT JOIN`,
      description: 'Temporary backend test. Do not edit or close.',
      status: 'ongoing', attendancePhase: 'signInOpen',
      date: now, startTime: now, eventStartedAt: now,
      locationName: 'Backend test only', pointsPerSignature: 1,
      noSignOut: false, ...zero,
      attendanceCounterVersion: 1, attendanceCounterBase: zero,
      createdAt: now, updatedAt: now,
    });
  });
  manifest.setupComplete = true;
  saveJson(manifestPath, manifest);
  console.log(`Setup complete: ${manifest.count} test students and one event.`);
  console.log('Attendance has NOT been submitted. Keep the manifest private.');
}
main().catch((error) => {
  console.error(error.message);
  console.error('Keep the manifest. Resume setup with --resume after resolving the error.');
  process.exitCode = 1;
});
