const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,writeBatch,serverTimestamp}=require('firebase/firestore');
const fs=require('fs');
const assert=require('node:assert/strict');
(async()=>{
 const rules=fs.readFileSync(require('node:path').join(__dirname, '../firestore.rules'),'utf8');
 const env=await initializeTestEnvironment({projectId:'demo-atlas-direct',firestore:{host:'127.0.0.1',port:8086,rules}});
 try{
 await env.clearFirestore();
 await env.withSecurityRulesDisabled(async ctx=>{
  for(const role of ['student','admin','superAdmin']){
   const db=ctx.firestore(),uid='email-'+role;
   await setDoc(doc(db,'users/'+uid),{uid,role,isActive:true,email:'old@example.test',emailVerified:true,displayName:'Keep Name',accountId:uid});
   await setDoc(doc(db,(role==='student'?'student_private':'admins')+'/'+uid),{uid,role,isActive:true,email:'old@example.test',emailVerified:true,faceEmbedding:[1,0,0]});
  }
 });
 function change(db,role,{otherUid,partial=false,tamper=false}={}){
  const uid=otherUid||'email-'+role,b=writeBatch(db),v={email:'new@example.test',emailVerified:true,emailUpdatedAt:serverTimestamp()};
  b.update(doc(db,'users/'+uid),{...v,...(tamper?{role:'superAdmin'}:{})});
  if(!partial)b.update(doc(db,(role==='student'?'student_private':'admins')+'/'+uid),v);
  return b.commit();
 }
 for(const role of ['student','admin','superAdmin']){
  const uid='email-'+role;
  const unverified=env.authenticatedContext(uid,{email:'new@example.test',email_verified:false}).firestore();
  await assertFails(change(unverified,role));
  const db=env.authenticatedContext(uid,{email:'new@example.test',email_verified:true}).firestore();
  await assertFails(change(db,role,{partial:true}));
  if(role==='student')await assertFails(change(db,role,{tamper:true}));
  await assertSucceeds(change(db,role));
  const profile=(await getDoc(doc(db,(role==='student'?'student_private':'admins')+'/'+uid))).data();
  assert.equal(profile.email,'new@example.test');
  assert.deepEqual(profile.faceEmbedding,[1,0,0]);
  assert.equal((await getDoc(doc(db,'users/'+uid))).data().displayName,'Keep Name');
 }
 const attacker=env.authenticatedContext('attacker',{email:'new@example.test',email_verified:true}).firestore();
 await assertFails(change(attacker,'student'));
 console.log('PASS: verified email mirrors update atomically for student, admin, superAdmin; unverified, wrong UID, role change and partial writes denied; names and face data preserved.');
 }finally{await env.cleanup();}
})().catch(e=>{console.error(e);process.exitCode=1;});
