# Optional local rule tests

These tests use only demo-prefixed Firestore emulator projects and do not deploy
anything. Install test dependencies and run from the project root:

```bat
npm --prefix validation install
node validation/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec --only firestore --project demo-atlas-upload --config firebase.validation.json "node validation/run.cjs"
```

Java is required by the emulator. These tests validate rule/transaction contracts,
not Flutter rendering or physical phones. Backend tests run separately with
`npm --prefix functions test`.
