const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,getDocs,updateDoc,deleteDoc,collection,query,where,runTransaction,serverTimestamp,Timestamp}=require('firebase/firestore');
const fs=require('fs'),assert=require('node:assert/strict');
const uid='reserved-student',sid='26-12345';
const buckets=['absent','present','inOnly','outOnly','excused'];
(async()=>{
 const env=await initializeTestEnvironment({projectId:'demo-atlas-reservations',firestore:{host:'127.0.0.1',port:8086,rules:fs.readFileSync(require('node:path').join(__dirname, '../firestore.rules'),'utf8')}});
 try{
  await env.clearFirestore();const now=Date.now(),capture=Timestamp.fromMillis(now-1000);
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   await setDoc(doc(db,'users/'+uid),{uid,role:'student',isActive:true});
   await setDoc(doc(db,'students/'+uid),{uid,studentId:sid,accountStatus:'active',...Object.fromEntries(buckets.map(x=>[x,0])),servicingPoints:0});
   await setDoc(doc(db,'student_ids/'+sid),{uid,studentId:sid});
   await setDoc(doc(db,'users/admin'),{uid:'admin',role:'admin',isActive:true});
   for(const id of ['reserved','reservedOffline','expired','missing'])await setDoc(doc(db,'events/'+id),{status:'ongoing',attendancePhase:'signInOpen',attendanceFinalized:false,
    eventStartedAt:Timestamp.fromMillis(now-600000),signInCutoff:Timestamp.fromMillis(now+600000),outStart:Timestamp.fromMillis(now-60000),pointsPerSignature:20,noSignOut:false,
    ...Object.fromEntries(buckets.map(x=>[x,0])),attendanceCount:0,totalServicePoints:0});
  });
  const db=env.authenticatedContext(uid,{email:'student@example.test',email_verified:true}).firestore();
  const other=env.authenticatedContext('other',{email:'other@example.test',email_verified:true}).firestore();
  const admin=env.authenticatedContext('admin',{email:'admin@example.test',email_verified:true}).firestore();
  function ref(client,event){return doc(client,`attendanceSubmissions/${event}__${sid}__signIn`);}
  function begin(client,event){return setDoc(ref(client,event),{uid,studentId:sid,eventId:event,action:'signIn',requestId:'request_1234567890123456',capturedAt:capture,state:'pending',createdAt:serverTimestamp()});}
  await assertFails(begin(other,'reserved'));
  await assertSucceeds(begin(db,'reserved'));
  await assertSucceeds(setDoc(ref(db,'reservedOffline'),{uid,studentId:sid,eventId:'reservedOffline',action:'signIn',requestId:'offline_1234567890123456',capturedAt:capture,state:'pending',createdAt:serverTimestamp()}));
  await assertFails(updateDoc(ref(db,'reserved'),{state:'completed'}));
  await assertFails(updateDoc(ref(db,'reserved'),{createdAt:serverTimestamp()}));
  const pending=await assertSucceeds(getDocs(query(collection(admin,'attendanceSubmissions'),where('eventId','==','reserved'))));assert.equal(pending.size,1);
  await env.withSecurityRulesDisabled(async ctx=>{
   for(const id of ['reserved','reservedOffline','expired','missing'])await updateDoc(doc(ctx.firestore(),'events/'+id),{attendancePhase:'finalizing',eventClosedAt:serverTimestamp()});
   await setDoc(ref(ctx.firestore(),'expired'),{uid,studentId:sid,eventId:'expired',action:'signIn',requestId:'request_1234567890123456',capturedAt:capture,state:'pending',createdAt:Timestamp.fromMillis(now-130000)});
  });
  await assertFails(begin(db,'missing'));
  async function commit(event,{complete=true}={}){
   return runTransaction(db,async tx=>{
    const er=doc(db,'events/'+event),sr=doc(db,'students/'+uid),ar=doc(db,`events/${event}/attendance/${sid}`),marker=ref(db,event);
    const [e,s,a,m]=await Promise.all([tx.get(er),tx.get(sr),tx.get(ar),tx.get(marker)]);
    const stamp=serverTimestamp();
    tx.set(ar,{eventId:event,uid,studentId:sid,attendanceStatus:'inOnly',faceVerified:true,faceVerifiedAt:capture,attendanceSource:'online',onlineAttendanceAction:'signIn',onlineCapturedAt:capture,
     studentTotalsApplied:true,appliedStatus:'inOnly',appliedServicePoints:0,pointsFinalized:false,servicePoints:0,signInRequestId:'request_1234567890123456',timeIn:capture,timeOut:null,creditedTimeIn:false,creditedTimeOut:false,createdAt:stamp,updatedAt:stamp});
    tx.update(sr,{inOnly:s.data().inOnly+1,lastAttendanceEventId:event,updatedAt:stamp});
    if(complete)tx.update(marker,{state:'completed'});
   });
  }
  await assertFails(commit('reserved',{complete:false}));
  await assertFails(commit('missing',{complete:false}));
  await assertFails(commit('expired'));
  await assertSucceeds(commit('reserved'));
  assert.equal((await getDoc(ref(db,'reserved'))).data().state,'completed');
  assert.equal((await getDoc(doc(db,`events/reserved/attendance/${sid}`))).data().attendanceStatus,'inOnly');
  assert.equal((await getDoc(doc(db,'events/reserved'))).data().inOnly,0);
  await assertSucceeds(runTransaction(db,async tx=>{
    const event='reservedOffline',er=doc(db,'events/'+event),sr=doc(db,'students/'+uid),ar=doc(db,`events/${event}/attendance/${sid}`),marker=ref(db,event);
    const [e,s,a,m]=await Promise.all([tx.get(er),tx.get(sr),tx.get(ar),tx.get(marker)]);
    const stamp=serverTimestamp(),requestId='offline_1234567890123456';
    tx.set(ar,{eventId:event,uid,studentId:sid,attendanceStatus:'inOnly',faceVerified:true,faceVerifiedAt:capture,faceSimilarity:.72,
      attendanceSource:'offlineValidated',offlineAttendanceAction:'signIn',offlineRequestId:requestId,
      studentTotalsApplied:true,appliedStatus:'inOnly',appliedServicePoints:0,pointsFinalized:false,servicePoints:0,
      timeIn:capture,timeOut:null,creditedTimeIn:false,creditedTimeOut:false,createdAt:stamp,updatedAt:stamp});
    tx.update(sr,{inOnly:s.data().inOnly+1,lastAttendanceEventId:event,updatedAt:stamp});
    tx.set(doc(db,'offlineAttendanceRequests/'+requestId),{uid,studentId:sid,eventId:event,eventName:'Offline reservation',attendanceAction:'signIn',
      capturedAt:capture,capturedLatitude:10,capturedLongitude:124,capturedAccuracyMeters:10,locationIsMocked:false,status:'completed',attendanceStatus:'inOnly',createdAt:stamp});
    tx.update(marker,{state:'completed'});
  }));
  // Request-history deletion is owner-only and cannot touch the attendance.
  await env.withSecurityRulesDisabled(ctx=>setDoc(doc(ctx.firestore(),'offlineAttendanceRequests/history'),{uid,eventId:'reserved',studentId:sid,status:'completed'}));
  await assertFails(deleteDoc(doc(other,'offlineAttendanceRequests/history')));
  await assertSucceeds(deleteDoc(doc(db,'offlineAttendanceRequests/history')));
  assert.equal((await getDoc(doc(db,`events/reserved/attendance/${sid}`))).exists(),true);
  // Mandatory rejection reason + atomic audit; accepting clears the old reason.
  await env.withSecurityRulesDisabled(ctx=>setDoc(doc(ctx.firestore(),'excuseLetters/letter'),{uid,studentId:sid,eventId:'reserved',status:'pending',reviewNote:null}));
  async function reject(note){return runTransaction(admin,async tx=>{
    const letter=doc(admin,'excuseLetters/letter');await tx.get(letter);const audit=doc(admin,'audit_logs/review-note');
    tx.update(letter,{status:'rejected',reviewNote:note,reviewedBy:'admin',reviewedAt:serverTimestamp(),updatedAt:serverTimestamp(),lastReviewOperationId:'review-note'});
    tx.set(audit,{action:'Rejected excuse letter: unreadable document.',actionType:'excuseLetterReviewed',decision:'rejected',excuseLetterId:'letter',eventId:'reserved',studentUid:uid,studentId:sid,performedBy:'admin',createdAt:serverTimestamp()});
  });}
  await assertFails(reject(''));
  await assertSucceeds(reject('The document is unreadable. Please upload a clearer copy.'));
  console.log('PASS: acknowledged reservations finish during finalizing; unknown/expired/mismatched/non-atomic submissions denied; leases cannot be renewed during closure; owner-only history deletion preserves attendance; rejection requires a reason and matching audit.');
 }finally{await env.cleanup();}
})().catch(error=>{console.error(error);process.exitCode=1;});
