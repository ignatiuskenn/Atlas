#!/usr/bin/env node
'use strict';
// Kept as a compatibility entry point. FaceNet enrollment checks existing
// student_private profiles directly; no registration-face initializer exists.
console.log('No initialization is required. ATLAS uses FaceNet-128 profiles directly.');
console.log('Existing 192-value profiles need an approved face update in the app.');
console.log('No Firestore data was changed.');
