/* eslint-disable */
const fs = require('node:fs');
const path = require('node:path');
const {initializeApp, applicationDefault} = require('firebase-admin/app');
const {getAuth} = require('firebase-admin/auth');
const {getFirestore} = require('firebase-admin/firestore');
const projectId = 'atlas-9b49e';
const planPath = path.join(__dirname, 'atlas-old-test-auth-cleanup-plan.json');
const pattern = /^atlasload_([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})_(\d{3})$/;
function isTest(user) {
  const match = pattern.exec(user.uid);
  return !!match && Number(match[2]) >= 1 && Number(match[2]) <= 340 &&
    user.email === `${user.uid}@example.invalid` &&
    /^ATLAS TEST \d{1,3}$/.test(user.displayName || '') &&
    !user.phoneNumber && !user.emailVerified &&
    Object.keys(user.customClaims || {}).length === 0 &&
    user.providerData.every((provider) => provider.providerId === 'password');
}
async function hasProfile(db, uid) {
  const docs = await db.getAll(...['users', 'students', 'admins', 'student_private']
    .map((collection) => db.collection(collection).doc(uid)));
  return docs.some((doc) => doc.exists);
}
async function main() {
  if (process.env.FIRESTORE_EMULATOR_HOST || process.env.FIREBASE_AUTH_EMULATOR_HOST) {
    throw new Error('Remove emulator environment variables before using this live-project script.');
  }
  initializeApp({credential: applicationDefault(), projectId});
  const auth = getAuth();
  const db = getFirestore();
  if (!process.argv.includes('--apply')) {
    const accounts = [];
    let pageToken;
    let excluded = 0;
    do {
      const page = await auth.listUsers(1000, pageToken);
      for (const user of page.users) {
        if (!isTest(user)) continue;
        if (await hasProfile(db, user.uid)) { excluded++; continue; }
        accounts.push({uid: user.uid, email: user.email,
          displayName: user.displayName, createdAt: user.metadata.creationTime});
      }
      pageToken = page.pageToken;
    } while (pageToken);
    const plan = {projectId, previewedAt: new Date().toISOString(), accounts};
    fs.writeFileSync(planPath, JSON.stringify(plan, null, 2));
    console.table(accounts);
    console.log(`Matching leftover test accounts: ${accounts.length}`);
    console.log(`Excluded because a profile still exists: ${excluded}`);
    console.log('Preview only. No accounts deleted.');
    console.log('Review the list, then run: node atlas_cleanup_old_test_auth.cjs --apply');
    return;
  }
  const plan = JSON.parse(fs.readFileSync(planPath, 'utf8'));
  if (plan.projectId !== projectId || !Array.isArray(plan.accounts) ||
      new Set(plan.accounts.map((a) => a.uid)).size !== plan.accounts.length ||
      !Number.isFinite(Date.parse(plan.previewedAt)) ||
      Date.now() - Date.parse(plan.previewedAt) > 24 * 60 * 60 * 1000) {
    throw new Error('Invalid or old preview. Run again without --apply first.');
  }
  // Validate the entire saved selection before making any deletion.
  const selected = [];
  for (const account of plan.accounts) {
    if (!pattern.test(account.uid) || account.email !== `${account.uid}@example.invalid`) {
      throw new Error('Invalid test identity in the plan. Nothing deleted.');
    }
    let user;
    try { user = await auth.getUser(account.uid); }
    catch (error) {
      if (error.code === 'auth/user-not-found') continue;
      throw error;
    }
    if (!isTest(user) || user.email !== account.email ||
        user.metadata.creationTime !== account.createdAt ||
        await hasProfile(db, user.uid)) {
      throw new Error(`Identity/profile changed for ${account.uid}. Run a fresh preview.`);
    }
    selected.push(account);
  }
  let deleted = 0;
  // Delete individually and recheck immediately; do not run any registration
  // or load-test setup concurrently with this cleanup.
  for (const account of selected) {
    const current = await auth.getUser(account.uid);
    if (!isTest(current) || current.metadata.creationTime !== account.createdAt ||
        await hasProfile(db, account.uid)) {
      throw new Error('Account changed during cleanup. Stopped; rerun preview.');
    }
    await auth.updateUser(account.uid, {disabled: true});
    await auth.revokeRefreshTokens(account.uid);
    await auth.deleteUser(account.uid);
    deleted++;
    if (deleted % 25 === 0 || deleted === selected.length) {
      console.log(`Deleted test Authentication accounts: ${deleted}/${selected.length}`);
    }
  }
  console.log(`Cleanup complete: ${deleted} test Authentication accounts deleted.`);
  console.log('No Firestore documents or Storage files were deleted.');
}
main().catch((error) => {console.error(error.message); process.exitCode = 1;});
