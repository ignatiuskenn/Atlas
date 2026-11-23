// Read-only preflight: ordered queries exclude documents missing order fields.
// Uses Application Default Credentials; never place credential keys in source.
const {initializeApp} = require('firebase-admin/app');
const {getFirestore, Timestamp} = require('firebase-admin/firestore');
initializeApp();
(async () => {
  const snapshot = await getFirestore().collection('events').get();
  const invalid = snapshot.docs.filter((doc) =>
    !(doc.get('date') instanceof Timestamp) ||
    !(doc.get('startTime') instanceof Timestamp));
  if (invalid.length) {
    console.error('Fix these event documents before enabling ordered pagination:');
    invalid.forEach((doc) => console.error(doc.id));
    console.error('Both date and startTime must be Firestore timestamps.');
    process.exitCode = 1;
  } else {
    console.log(`PASS: all ${snapshot.size} events have timestamp sort fields.`);
  }
})().catch((error) => {console.error(error.message); process.exitCode = 1;});
