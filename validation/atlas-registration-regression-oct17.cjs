const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,getDocs,collection,writeBatch,serverTimestamp,updateDoc,deleteDoc}=require('firebase/firestore');
const fs=require('fs');
const assert=require('node:assert/strict');
const vector=Array(192).fill(0);vector[0]=1;
(async()=>{
 const env=await initializeTestEnvironment({projectId:'demo-atlas-direct',firestore:{host:'127.0.0.1',port:8086,rules:fs.readFileSync(require('node:path').join(__dirname, '../firestore.rules'),'utf8')}});
 try{
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   await setDoc(doc(db,'registration_face_state/roster'),{ready:true,revision:1,updatedAt:new Date()});
   for(const id of ['26-91001','26-91002','26-91003'])await setDoc(doc(db,'eligible_students/'+id),{firstName:'Alina',lastName:'Test',middleName:null,yearLevel:3,section:'QA1',isActive:true,claimedBy:null,claimedAt:null});
  });
  const verified=uid=>env.authenticatedContext(uid,{email:uid+'@example.test',email_verified:true}).firestore();
  const unverified=env.authenticatedContext('pending',{email:'pending@example.test',email_verified:false}).firestore();
  function commit(db,uid,id,revision,includeFace=true){
   const b=writeBatch(db),stamp=serverTimestamp();
   b.set(doc(db,'student_ids/'+id),{studentId:id,uid,createdAt:stamp});
   b.set(doc(db,'users/'+uid),{uid,accountId:id,role:'student',displayName:'Alina Test',email:uid+'@example.test',emailVerified:true,photoUrl:null,isActive:true,createdAt:stamp,updatedAt:stamp});
   b.set(doc(db,'students/'+uid),{uid,studentId:id,firstName:'Alina',middleName:null,lastName:'Test',yearLevel:3,section:'QA1',servicingPoints:0,absent:0,present:0,inOnly:0,outOnly:0,excused:0,faceEnrolled:true,accountStatus:'active',createdAt:stamp,updatedAt:stamp});
   const data={uid,faceEmbedding:vector,embeddingModel:'mobilefacenet',embeddingModelVersion:'3.0',embeddingDimension:192};
   b.set(doc(db,'student_private/'+uid),{...data,email:uid+'@example.test',emailVerified:true,biometricConsentAt:stamp,biometricUpdatedAt:stamp});
   if(includeFace)b.set(doc(db,'registration_faces/'+uid),{...data,createdAt:stamp});
   b.update(doc(db,'eligible_students/'+id),{claimedBy:uid,claimedAt:stamp});
   b.update(doc(db,'registration_face_state/roster'),{revision,updatedAt:stamp});
   return b.commit();
  }
  await assertSucceeds(getDocs(collection(unverified,'registration_faces')));
  await assertFails(getDocs(collection(env.unauthenticatedContext().firestore(),'registration_faces')));
  await assertFails(commit(unverified,'pending','26-91001',2));
  await assertFails(commit(verified('u1'),'u1','26-91001',2,false));
  await assertSucceeds(commit(verified('u1'),'u1','26-91001',2));
  assert.equal((await getDoc(doc(verified('u1'),'students/u1'))).data().servicingPoints,0);
  await assertFails(getDoc(doc(unverified,'student_private/u1')));
  await assertSucceeds(getDocs(collection(unverified,'registration_faces')));
  await assertFails(updateDoc(doc(verified('u1'),'registration_faces/u1'),{faceEmbedding:vector}));
  await assertFails(updateDoc(doc(verified('u1'),'registration_face_state/roster'),{revision:3,updatedAt:serverTimestamp()}));
  await assertFails(commit(verified('u2'),'u2','26-91002',2));
  // The rules can enforce atomic revision advancement, but NOT cosine matching.
  // A modified client with the same vector and the correct revision can commit.
  await assertSucceeds(commit(verified('u2'),'u2','26-91002',3));
  await assertFails(deleteDoc(doc(verified('u1'),'registration_faces/u1')));
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   await setDoc(doc(db,'users/admin'),{uid:'admin',role:'admin',isActive:true});
   await updateDoc(doc(db,'students/u1'),{accountStatus:'deleting',deletionAuditId:'receipt1'});
   await setDoc(doc(db,'audit_logs/receipt1'),{actionType:'studentDeleted',targetUid:'u1',studentId:'26-91001',dataCleaned:true,authDeleted:true,status:'completed'});
  });
  await assertSucceeds(deleteDoc(doc(verified('admin'),'registration_faces/u1')));
  console.log('PASS: full rules compile; verified atomic registration; required template; private email isolation; pending-account template access; anonymous denial; immutable templates; revision enforcement; authorized cleanup. Confirmed modified-client matching bypass remains possible.');
 } finally {await env.cleanup();}
})().catch(e=>{console.error(e);process.exitCode=1;});
