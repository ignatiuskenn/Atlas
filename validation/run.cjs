if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error('Run with the Firestore emulator; production writes are forbidden.');
const {spawnSync}=require('node:child_process');
const path=require('node:path');
for(const file of ["atlas-deferred-attendance-test-oct17.cjs", "atlas-reservations-oct17.cjs", "atlas-registration-regression-oct17.cjs", "atlas-email-regression-oct17.cjs"]){const result=spawnSync(process.execPath,[path.join(__dirname,file)],{stdio:'inherit',env:process.env});if(result.status!==0)process.exit(result.status||1);}
