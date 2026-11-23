const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,updateDoc,runTransaction,serverTimestamp,Timestamp,deleteField}=require('firebase/firestore');
const fs=require('fs'),assert=require('node:assert/strict');
const uid='face-student',studentId='26-12345';
const fields=['absent','present','inOnly','outOnly','excused'];
let serial=0;
(async()=>{
 const env=await initializeTestEnvironment({projectId:'demo-atlas-upload',firestore:{host:'127.0.0.1',port:8086,rules:fs.readFileSync(require('node:path').join(__dirname, '../firestore.rules'),'utf8')}});
 try{
 await env.clearFirestore();
 const now=Date.now();
 await env.withSecurityRulesDisabled(async ctx=>{
  const db=ctx.firestore();
  await setDoc(doc(db,'users/'+uid),{uid,role:'student',isActive:true});
  await setDoc(doc(db,'students/'+uid),{uid,studentId,accountStatus:'active',...Object.fromEntries(fields.map(k=>[k,0])),servicingPoints:0});
  await setDoc(doc(db,'student_ids/'+studentId),{uid,studentId});
  for(const id of ['ongoing','closed','offline','badtime']){
   const closed=id==='closed'||id==='offline';
   await setDoc(doc(db,'events/'+id),{
    status:closed?'closed':'ongoing',attendancePhase:closed?'closed':'signInOpen',attendanceFinalized:closed,
    eventStartedAt:Timestamp.fromMillis(now-600000),signInCutoff:Timestamp.fromMillis(closed?now-120000:now+600000),
    outStart:Timestamp.fromMillis(now-60000),eventClosedAt:closed?Timestamp.fromMillis(now-1000):null,
    pointsPerSignature:20,noSignOut:false,...Object.fromEntries(fields.map(k=>[k,k==='absent'&&closed?1:0])),
    attendanceCount:closed?1:0,totalServicePoints:closed?40:0,
   });
   if(closed)await setDoc(doc(db,`events/${id}/attendance/${studentId}`),{
    eventId:id,uid,studentId,attendanceStatus:'absent',appliedStatus:'absent',
    appliedServicePoints:40,servicePoints:40,pointsFinalized:true,studentTotalsApplied:true,
    timeIn:null,timeOut:null,createdAt:Timestamp.fromMillis(now-600000),
   });
  }
  await updateDoc(doc(db,'students/'+uid),{absent:2,servicingPoints:80});
 });
 const db=env.authenticatedContext(uid,{email:'face@example.test',email_verified:true}).firestore();
 async function submit(client,id,action,capturedMillis,{legacy=false,offlineScore,forceEventWrite=false,omitStudent=false}={}){
  console.log('TRY',id,action,{legacy,offlineScore,forceEventWrite,omitStudent});
  return runTransaction(client,async tx=>{
   const er=doc(client,'events/'+id),sr=doc(client,'students/'+uid),ar=doc(client,`events/${id}/attendance/${studentId}`);
   const [eSnap,sSnap,aSnap]=await Promise.all([tx.get(er),tx.get(sr),tx.get(ar)]);
   const e=eSnap.data(),s=sSnap.data(),a=aSnap.data()||{},old=aSnap.exists()?a.appliedStatus:null;
   const other=action==='signIn'?old==='outOnly':old==='inOnly';
   const next=other?'present':action==='signIn'?'inOnly':'outOnly';
   const closed=e.status==='closed',points=closed&&next!=='present'?20:0,oldPoints=a.appliedServicePoints||0;
   const stamp=serverTimestamp(),capture=Timestamp.fromMillis(capturedMillis),req=('request'+(++serial)).padEnd(32,'x');
   const payload={eventId:id,uid,studentId,attendanceStatus:next,manualStatus:deleteField(),faceVerified:true,faceVerifiedAt:capture,
    attendanceSource:'online',onlineAttendanceAction:action,onlineCapturedAt:capture,
    studentTotalsApplied:true,appliedStatus:next,appliedServicePoints:points,pointsFinalized:closed,
    pointsFinalizedAt:closed?stamp:deleteField(),servicePoints:points,
    [action==='signIn'?'signInRequestId':'signOutRequestId']:req,
    timeIn:action==='signIn'?capture:other?(a.timeIn||null):null,
    timeOut:action==='signOut'?capture:other?(a.timeOut||null):null,
    creditedTimeIn:action==='signOut'&&other&&!(a.timeIn instanceof Timestamp),
    creditedTimeOut:action==='signIn'&&other&&!(a.timeOut instanceof Timestamp),updatedAt:stamp};
   if(!aSnap.exists())payload.createdAt=stamp;
   if(legacy){delete payload.onlineAttendanceAction;delete payload.onlineCapturedAt;}
   if(offlineScore!==undefined){
    delete payload.onlineAttendanceAction;delete payload.onlineCapturedAt;
    delete payload[action==='signIn'?'signInRequestId':'signOutRequestId'];
    Object.assign(payload,{attendanceSource:'offlineValidated',faceSimilarity:offlineScore,offlineRequestId:req,offlineAttendanceAction:action});
    tx.set(doc(client,'offlineAttendanceRequests/'+req),{uid,studentId,eventId:id,eventName:'Test event',attendanceAction:action,
     capturedAt:capture,capturedLatitude:10,capturedLongitude:124,capturedAccuracyMeters:10,
     locationIsMocked:false,status:'completed',attendanceStatus:next,createdAt:stamp});
   }
   const sc={},ec={};for(const f of fields){const delta=(f===next?1:0)-(f===old?1:0);if(delta){sc[f]=Math.max(0,(s[f]||0)+delta);ec[f]=Math.max(0,(e[f]||0)+delta);}}
   if(points!==oldPoints){sc.servicingPoints=Math.max(0,(s.servicingPoints||0)+points-oldPoints);ec.totalServicePoints=Math.max(0,(e.totalServicePoints||0)+points-oldPoints);}
   if(!aSnap.exists())ec.attendanceCount=(e.attendanceCount||0)+1;
   tx.set(ar,payload,{merge:true});
   if(closed || forceEventWrite) tx.update(er,{...ec,lastAttendanceStudentId:studentId,updatedAt:stamp});
   if(!omitStudent) tx.update(sr,{...sc,lastAttendanceEventId:id,updatedAt:stamp});
  });
 }
 await assertFails(submit(db,'ongoing','signIn',now-500,{legacy:true}));
 await assertFails(submit(db,'ongoing','signIn',now-500,{forceEventWrite:true}));
 await assertFails(submit(db,'ongoing','signIn',now-500,{omitStudent:true}));
 await assertSucceeds(submit(db,'ongoing','signIn',now-500));
 await env.withSecurityRulesDisabled(ctx=>updateDoc(doc(ctx.firestore(),'events/ongoing'),{attendancePhase:'signOutOpen'}));
 await assertSucceeds(submit(db,'ongoing','signOut',now-400));
 assert.equal((await getDoc(doc(db,'events/ongoing'))).data().present,0);
 assert.equal((await getDoc(doc(db,'students/'+uid))).data().present,1);
 await assertSucceeds(submit(db,'closed','signIn',now-180000));
 let s=(await getDoc(doc(db,'students/'+uid))).data();
 assert.equal(s.absent,1);assert.equal(s.inOnly,1);assert.equal(s.servicingPoints,60);
 await assertSucceeds(submit(db,'closed','signOut',now-30000));
 s=(await getDoc(doc(db,'students/'+uid))).data();assert.equal(s.inOnly,0);assert.equal(s.present,2);assert.equal(s.servicingPoints,40);
 await assertFails(submit(db,'offline','signIn',now-180000,{offlineScore:.69}));
 await assertSucceeds(submit(db,'offline','signIn',now-180000,{offlineScore:.72}));
 const unverified=env.authenticatedContext(uid,{email:'face@example.test',email_verified:false}).firestore();
 await assertFails(submit(unverified,'badtime','signIn',now-500));
 await assertFails(submit(db,'badtime','signIn',now-10000000));
 await assertFails(submit(db,'badtime','signIn',now+3600000));
 const wrong=env.authenticatedContext('wrong-student',{email:'wrong@example.test',email_verified:true}).firestore();
 await assertFails(submit(wrong,'badtime','signIn',now-500));
 await env.withSecurityRulesDisabled(ctx=>updateDoc(doc(ctx.firestore(),'events/badtime'),{attendancePhase:'finalizing'}));
 await assertFails(submit(db,'badtime','signIn',now-500));
 // Independent students share one read-only event during the check-in burst.
 const burstEvent='burst';
 await env.withSecurityRulesDisabled(async ctx=>{
  const admin=ctx.firestore(),source=(await getDoc(doc(admin,'events/ongoing'))).data();
  await setDoc(doc(admin,'events/'+burstEvent),{...source,attendancePhase:'signInOpen'});
  for(let i=0;i<12;i++){
   const u='burst-'+i,id='26-'+String(80000+i);
   await setDoc(doc(admin,'users/'+u),{uid:u,role:'student',isActive:true});
   await setDoc(doc(admin,'students/'+u),{uid:u,studentId:id,accountStatus:'active',...Object.fromEntries(fields.map(k=>[k,0])),servicingPoints:0});
   await setDoc(doc(admin,'student_ids/'+id),{uid:u,studentId:id});
  }
 });
 const eventBefore=(await getDoc(doc(db,'events/'+burstEvent))).data();
 await Promise.all(Array.from({length:12},async(_,i)=>{
  const u='burst-'+i,id='26-'+String(80000+i),client=env.authenticatedContext(u,{email:u+'@example.test',email_verified:true}).firestore();
  await assertSucceeds(runTransaction(client,async tx=>{
   const er=doc(client,'events/'+burstEvent),sr=doc(client,'students/'+u),ar=doc(client,`events/${burstEvent}/attendance/${id}`);
   await Promise.all([tx.get(er),tx.get(sr),tx.get(ar)]);
   const capture=Timestamp.fromMillis(now-500),stamp=serverTimestamp();
   tx.set(ar,{eventId:burstEvent,uid:u,studentId:id,attendanceStatus:'inOnly',faceVerified:true,faceVerifiedAt:capture,
    attendanceSource:'online',onlineAttendanceAction:'signIn',onlineCapturedAt:capture,studentTotalsApplied:true,
    appliedStatus:'inOnly',appliedServicePoints:0,pointsFinalized:false,servicePoints:0,
    signInRequestId:('burst-request-'+i).padEnd(32,'x'),timeIn:capture,timeOut:null,
    creditedTimeIn:false,creditedTimeOut:false,createdAt:stamp,updatedAt:stamp});
   tx.update(sr,{inOnly:1,lastAttendanceEventId:burstEvent,updatedAt:stamp});
  }));
  assert.equal((await getDoc(doc(client,'students/'+u))).data().inOnly,1);
 }));
 assert.deepEqual((await getDoc(doc(db,'events/'+burstEvent))).data(),eventBefore);
 console.log('PASS: 12 concurrent independent student transactions succeeded without changing the shared event; wrong UID and finalizing submissions denied.');
 console.log('PASS: legacy missing metadata denied; new online sign-in/out allowed; closed absent->inOnly->present updates all counters and 40->20->0 points; offline .72 accepted and .69 denied; unverified and out-of-window/future captures denied.');
 }finally{await env.cleanup();}
})().catch(e=>{console.error(e);process.exitCode=1;});
