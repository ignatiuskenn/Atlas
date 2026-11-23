const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,getDocs,collection,writeBatch,serverTimestamp,updateDoc,deleteDoc}=require('firebase/firestore');
const fs=require('fs');
const assert=require('node:assert/strict');
const vector=Array(128).fill(0);vector[0]=1;
(async()=>{
 const env=await initializeTestEnvironment({projectId:'demo-atlas-facenet128',firestore:{host:'127.0.0.1',port:8096,rules:fs.readFileSync(require('path').join(__dirname,'../firestore.rules'),'utf8')}});
 try{
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   for(const id of ['26-91001','26-91002','26-91003'])await setDoc(doc(db,'eligible_students/'+id),{firstName:'Alina',lastName:'Test',middleName:null,yearLevel:3,section:'QA1',isActive:true,claimedBy:null,claimedAt:null});
  });
  const verified=uid=>env.authenticatedContext(uid,{email:uid+'@example.test',email_verified:true}).firestore();
  const unverified=env.authenticatedContext('pending',{email:'pending@example.test',email_verified:false}).firestore();
  function commit(db,uid,id,revision,includeFace=true){
   const b=writeBatch(db),stamp=serverTimestamp();
   b.set(doc(db,'student_ids/'+id),{studentId:id,uid,createdAt:stamp});
   b.set(doc(db,'users/'+uid),{uid,accountId:id,role:'student',displayName:'Alina Test',email:uid+'@example.test',emailVerified:true,photoUrl:null,isActive:true,createdAt:stamp,updatedAt:stamp});
   b.set(doc(db,'students/'+uid),{uid,studentId:id,firstName:'Alina',middleName:null,lastName:'Test',yearLevel:3,section:'QA1',servicingPoints:0,absent:0,present:0,inOnly:0,outOnly:0,excused:0,faceEnrolled:true,accountStatus:'active',createdAt:stamp,updatedAt:stamp});
   const data={uid,faceEmbedding:vector,embeddingModel:'facenet128',embeddingModelVersion:'1.0-box-rgb-prewhiten',embeddingDimension:128};
   b.set(doc(db,'student_private/'+uid),{...data,email:uid+'@example.test',emailVerified:true,biometricConsentAt:stamp,biometricUpdatedAt:stamp});
   if(includeFace)b.set(doc(db,'registration_faces/'+uid),{...data,createdAt:stamp});
   b.update(doc(db,'eligible_students/'+id),{claimedBy:uid,claimedAt:stamp});
   return b.commit();
  }
  await assertFails(getDocs(collection(unverified,'registration_faces')));
  await assertFails(commit(unverified,'pending','26-91001',2,false));
  await assertFails(commit(verified('u1'),'u1','26-91001',2,true));
  await assertSucceeds(commit(verified('u1'),'u1','26-91001',2,false));
  assert.equal((await getDoc(doc(verified('u1'),'students/u1'))).data().servicingPoints,0);
  assert.equal((await getDoc(doc(verified('u1'),'student_private/u1'))).data().faceEmbedding.length,128);
  await assertFails(getDoc(doc(unverified,'student_private/u1')));
  // A second eligible student may now register the same embedding.
  await assertSucceeds(commit(verified('u2'),'u2','26-91002',2,false));
  // Claimed IDs and existing identities remain protected.
  await assertFails(commit(verified('u3'),'u3','26-91001',2,false));
  await assertFails(commit(verified('u1'),'u1','26-91003',2,false));
  await assertFails(updateDoc(doc(verified('u1'),'registration_face_state/roster'),{revision:3,updatedAt:serverTimestamp()}));
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   await setDoc(doc(db,'users/admin'),{uid:'admin',role:'admin',isActive:true});
   await updateDoc(doc(db,'students/u1'),{accountStatus:'deleting',deletionAuditId:'receipt1'});
   await setDoc(doc(db,'audit_logs/receipt1'),{actionType:'studentDeleted',targetUid:'u1',studentId:'26-91001',dataCleaned:true,authDeleted:true,status:'completed'});
  });
  await assertFails(deleteDoc(doc(verified('admin'),'registration_faces/u1')));
  console.log('PASS: verified registration remains atomic without a face-list initializer; unverified registration, claimed IDs and account reuse denied. Rules intentionally cannot enforce cosine matching.');
 } finally {await env.cleanup();}
})().catch(e=>{console.error(e);process.exitCode=1;});
