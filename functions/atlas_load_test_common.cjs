/* eslint-disable */
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const {initializeApp, applicationDefault} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {getAuth} = require('firebase-admin/auth');
const projectId = 'atlas-9b49e';
const manifestPath = path.join(__dirname, 'atlas-load-test-manifest.json');
const fields = ['present', 'absent', 'excused', 'inOnly', 'outOnly',
  'totalServicePoints', 'attendanceCount'];
function connect() {
  if (process.env.FIRESTORE_EMULATOR_HOST || process.env.FIREBASE_AUTH_EMULATOR_HOST) {
    throw new Error('These scripts target the live project. Remove emulator variables first.');
  }
  initializeApp({credential: applicationDefault(), projectId});
  return {db: getFirestore(), auth: getAuth()};
}
function saveJson(file, data) {
  const temp = file + '.tmp';
  fs.writeFileSync(temp, JSON.stringify(data, null, 2), {mode: 0o600});
  fs.renameSync(temp, file);
}
function identity(runId, index) {
  const suffix = String(index).padStart(3, '0');
  const uid = `atlasload_${runId}_${suffix}`;
  return {uid, studentId: `LOAD-${runId.slice(0, 8).toUpperCase()}-${suffix}`,
    email: `${uid}@example.invalid`};
}
function validate(manifest, complete = true) {
  if (!manifest || manifest.projectId !== projectId ||
      !/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(manifest.runId || '') ||
      manifest.eventId !== `atlasload_${manifest.runId}_event` ||
      !Number.isInteger(manifest.count) || manifest.count < 1 || manifest.count > 340 ||
      !Array.isArray(manifest.accounts) || manifest.accounts.length > manifest.count ||
      (complete && (manifest.setupComplete !== true || manifest.accounts.length !== manifest.count))) {
    throw new Error('Invalid test manifest. Keep it; do not bypass validation.');
  }
  manifest.accounts.forEach((account, i) => {
    const expected = identity(manifest.runId, i + 1);
    if (['uid', 'studentId', 'email'].some((key) => account[key] !== expected[key]) ||
        (complete && account.setupComplete !== true)) {
      throw new Error('A manifest identity is not a matching test identity.');
    }
  });
  return manifest;
}
function readManifest(file = manifestPath, complete = true) {
  return validate(JSON.parse(fs.readFileSync(file, 'utf8')), complete);
}
function owned(doc, runId) {
  return doc.exists && doc.get('loadTest') === true && doc.get('loadTestRunId') === runId;
}
function reportPath(manifest) {
  return path.join(__dirname, `atlas-load-test-results-${manifest.runId}.json`);
}
function shardId(eventId, studentId) {
  return crypto.createHash('sha256').update(eventId).digest('hex') + '_' +
    (crypto.createHash('sha256').update(studentId.trim().toUpperCase())
      .digest().readUInt32BE(0) % 64);
}
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
async function mapLimit(items, limit, work) {
  let next = 0;
  const results = new Array(items.length);
  await Promise.all(Array.from({length: Math.min(limit, items.length)}, async () => {
    while (next < items.length) {
      const index = next++;
      results[index] = await work(items[index], index);
    }
  }));
  return results;
}
module.exports = {fs, path, crypto, projectId, manifestPath, fields, connect,
  saveJson, identity, validate, readManifest, owned, reportPath, shardId,
  delay, mapLimit};
