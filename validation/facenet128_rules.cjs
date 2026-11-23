const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,getDocs,collection,updateDoc,writeBatch,Timestamp,serverTimestamp}=require('firebase/firestore');
const fs=require('fs'), assert=require('node:assert/strict');
const rules=fs.readFileSync(require('path').join(__dirname,'../firestore.rules'),'utf8');
(async()=>{
const env=await initializeTestEnvironment({projectId:'demo-atlas-facenet128',firestore:{host:'127.0.0.1',port:8096,rules}});
try {
 await env.clearFirestore();
 await env.withSecurityRulesDisabled(async c=>{const db=c.firestore();
 for(const [uid,role,id] of [['student','student','23-00001'],['other','student','23-00002'],['admin','admin','ADMIN-001']]){
 await setDoc(doc(db,'users/'+uid),{uid,role,isActive:true,accountId:id,displayName:uid+' Test',email:uid+'@example.test'});
 if(role==='student'){
 await setDoc(doc(db,'students/'+uid),{uid,studentId:id,firstName:uid,lastName:'Test',accountStatus:'active',faceEnrolled:true});
 await setDoc(doc(db,'student_ids/'+id),{uid,studentId:id});
 await setDoc(doc(db,'student_private/'+uid),{uid,email:uid+'@example.test',emailVerified:true,faceEmbedding:Array(192).fill(0.1),embeddingModel:'mobilefacenet',embeddingModelVersion:'3.0',embeddingDimension:192,biometricConsentAt:Timestamp.fromMillis(1000),biometricUpdatedAt:Timestamp.fromMillis(1000)});
 }else await setDoc(doc(db,'admins/'+uid),{uid,role,isActive:true,adminId:id,fullName:'Admin Test'});
 }
 });
 const client=id=>env.authenticatedContext(id,{email_verified:true,email:id+'@example.test'}).firestore();
 const s=client('student'),o=client('other'),a=client('admin');
 let reqId='12345678901234567890';
 const base={uid:'student',studentId:'23-00001',studentName:'student Test',requestId:reqId,reason:'Replace my old facial data',status:'pending',createdAt:serverTimestamp()};
 await assertSucceeds(setDoc(doc(s,'face_change_requests/student'),base));
 await assertFails(setDoc(doc(s,'face_change_requests/student'),{...base,requestId:'00000000000000000000'}));
 await assertFails(getDoc(doc(o,'face_change_requests/student')));
 await assertFails(getDocs(collection(s,'face_change_requests')));
 await assertSucceeds(getDocs(collection(a,'face_change_requests')));
 await assertFails(updateDoc(doc(s,'face_change_requests/student'),{status:'approved',approvedAt:serverTimestamp()}));
 await assertFails(updateDoc(doc(a,'face_change_requests/student'),{status:'approved',approvedAt:serverTimestamp(),reviewedAt:serverTimestamp(),reviewedBy:'admin',performedByName:'Admin Test',performedByAdminId:'ADMIN-001'}));
 async function review(approved=true){const b=writeBatch(a),decision=approved?'approved':'rejected';
 b.update(doc(a,'face_change_requests/student'),{status:decision,reviewedAt:serverTimestamp(),reviewedBy:'admin',performedByName:'Admin Test',performedByAdminId:'ADMIN-001',...(approved?{approvedAt:serverTimestamp()}:{rejectionReason:'Please explain why you need it'})});
 b.set(doc(a,`audit_logs/face_${reqId}_${decision}`),{performedBy:'admin',performedByName:'Admin Test',performedByAdminId:'ADMIN-001',targetUid:'student',faceRequestId:reqId,decision,actionType:'faceChangeReviewed',action:'Reviewed facial update',createdAt:serverTimestamp()});return b.commit();}
 await assertSucceeds(review());
 console.log('PASS create, single active request, owner/admin access and atomic approval audit.');
 const changes={faceEmbedding:Array(128).fill(.2),embeddingModel:'facenet128',embeddingModelVersion:'1.0-box-rgb-prewhiten',embeddingDimension:128,biometricConsentAt:serverTimestamp(),biometricUpdatedAt:serverTimestamp()};
 await assertFails(updateDoc(doc(s,'student_private/student'),changes));
 async function complete({withPrivate=true,withAudit=true}={}){const b=writeBatch(s);
 if(withPrivate)b.update(doc(s,'student_private/student'),changes);
 b.update(doc(s,'face_change_requests/student'),{status:'completed',completedAt:serverTimestamp()});
 if(withAudit)b.set(doc(s,`audit_logs/face_${reqId}_completed`),{performedBy:'student',performedByName:'student Test',targetUid:'student',faceRequestId:reqId,actionType:'faceChangeCompleted',action:'Student updated facial data after approval',createdAt:serverTimestamp()});return b.commit();}
 await assertFails(complete({withPrivate:false}));
 await assertFails(complete({withAudit:false}));
 const good={...changes};
 for(const invalid of [
  {...good,faceEmbedding:Array(192).fill(.2),embeddingDimension:192,embeddingModel:'mobilefacenet',embeddingModelVersion:'3.0'},
  {...good,embeddingModelVersion:'wrong-processing'},
  {...good,embeddingDimension:192},
  {...good,faceEmbedding:Array(127).fill(.2)}
 ]){
  Object.assign(changes,invalid);await assertFails(complete());
 }
 Object.assign(changes,good);
 await assertSucceeds(complete());
 assert.equal((await getDoc(doc(s,'student_private/student'))).data().faceEmbedding.length,128);
 assert.equal((await getDoc(doc(s,'student_private/student'))).data().embeddingModel,'facenet128');
 console.log('PASS legacy 192-D profile migrated atomically to exact FaceNet-128; incorrect model/version/dimension denied.');
 await assertFails(complete());
 assert.equal((await getDoc(doc(s,'student_private/student'))).data().faceEmbedding[0],.2);
 console.log('PASS replacement requires fresh approval + face write + completion audit atomically; approval reuse denied.');
 // A completed update does not permanently lock the student out.
 reqId='44444444444444444444';base.requestId=reqId;changes.faceEmbedding=Array(128).fill(.3);
 await assertSucceeds(setDoc(doc(s,'face_change_requests/student'),base));
 await assertFails(complete());
 await assertSucceeds(review());
 await assertSucceeds(complete());
 assert.equal((await getDoc(doc(s,'student_private/student'))).data().faceEmbedding[0],.3);
 console.log('PASS second face replacement succeeds only after a NEW request and NEW approval.');
 // Expiry uses server rules, independent of a tampered client clock.
 await env.withSecurityRulesDisabled(async c=>{
 await updateDoc(doc(c.firestore(),'face_change_requests/student'),{status:'approved',approvedAt:Timestamp.fromMillis(Date.now()-25*3600000)});
 await setDoc(doc(c.firestore(),`audit_logs/face_${reqId}_completed`),{}, {merge:false});
 });
 await assertFails(complete());
 await assertSucceeds(setDoc(doc(s,'face_change_requests/student'),{...base,requestId:'22222222222222222222'}));
 await assertSucceeds(updateDoc(doc(s,'face_change_requests/student'),{status:'cancelled',cancelledAt:serverTimestamp()}));
 await assertSucceeds(setDoc(doc(s,'face_change_requests/student'),base));
 await assertSucceeds(review(false));
 await assertSucceeds(setDoc(doc(s,'face_change_requests/student'),{...base,requestId:'33333333333333333333'}));
 console.log('PASS expired approvals denied; expired/rejected/cancelled requests can be replaced.');
 await assertSucceeds(getDocs(collection(s,'student_private')));
 await assertSucceeds(getDocs(collection(client('new-registration'),'student_private')));
 await assertFails(getDocs(collection(env.unauthenticatedContext().firestore(),'student_private')));
 await assertFails(getDocs(collection(env.authenticatedContext('unverified',{email_verified:false}).firestore(),'student_private')));
 await assertFails(updateDoc(doc(o,'student_private/student'),changes));
 await env.withSecurityRulesDisabled(async c=>setDoc(doc(c.firestore(),'atlas_maintenance_control/state'),{active:true,scope:'all'}));
 await assertFails(updateDoc(doc(a,'face_change_requests/student'),{status:'rejected'}));
 await assertFails(updateDoc(doc(s,'face_change_requests/student'),{status:'cancelled',cancelledAt:serverTimestamp()}));
 console.log('PASS verified/active-student duplicate-read access, anonymous denial, other-owner writes denied, maintenance blocks writes.');
}finally{await env.cleanup();}
})().catch(e=>{console.error(e);process.exitCode=1;});
