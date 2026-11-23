/* eslint-disable */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

function fixture() {
  const docs = new Map();
  class Timestamp {
    constructor(ms) { this.ms = ms; }
    toMillis() { return this.ms; }
    static fromMillis(ms) { return new Timestamp(ms); }
  }
  const snap = (ref) => ({ref, id: ref.id, exists: docs.has(ref.path),
    data: () => docs.get(ref.path), get: (key) => docs.get(ref.path)?.[key]});
  const ref = (p) => ({path: p, id: p.split('/').at(-1),
    collection: (name) => query(p + '/' + name), get: async () => snap(ref(p))});
  function query(p, cursor = '', cap = Infinity, filter = null) {
    return {doc: (id) => ref(p + '/' + id),
      orderBy: () => query(p, cursor, cap, filter),
      startAfter: (id) => query(p, id, cap, filter),
      limit: (n) => query(p, cursor, n, filter),
      where: (key, op, value) => query(p, cursor, cap, [key, value]),
      get: async () => {
        const rows = [...docs.keys()].filter((key) =>
          key.startsWith(p + '/') && key.split('/').length === p.split('/').length + 1
        ).sort().filter((key) => key.split('/').at(-1) > cursor &&
          (!filter || docs.get(key)[filter[0]] === filter[1])).slice(0, cap);
        const result = rows.map((key) => snap(ref(key)));
        return {docs: result, size: result.length, empty: !result.length};
      }};
  }
  let writes = 0;
  const db = {collection: query, getAll: async (...refs) => refs.map(snap),
    runTransaction: async (fn) => {
      const mutations = [];
      const tx = {get: async (r) => snap(r),
        set: (r, d, opts) => mutations.push([r, d, opts?.merge]),
        update: (r, d) => mutations.push([r, d, true]),
        create: (r, d) => mutations.push([r, d, false])};
      const result = await fn(tx);
      for (const [r, d, merge] of mutations) {
        if (!merge && docs.has(r.path)) throw Error('Already exists');
        const data = {...(merge ? docs.get(r.path) : {}), ...d};
        for (const [k,v] of Object.entries(data)) {
          if (v === 'DELETE') delete data[k];
        }
        docs.set(r.path, data); writes++;
      }
      return result;
    }};
  class HttpsError extends Error {
    constructor(code, message) { super(message); this.code = code; }
  }
  const exports = {};
  const dependencies = {
    './maintenance_access': {assertMaintenanceAvailable: async () => {}, withMaintenanceWrite: async (_, apply) => apply()},
    './global_options': {},
    './attendance_counters': {ensureEventCounters: async () => {},
      flushEventCounters: async () => {}, writeCounterDelta: () => {}},
    './attendance_reconciliation_policy': {},
    './notification_policy': {sendFreshNotification: async () => 'sent'},
    'firebase-admin/app': {getApps: () => [1]},
    'firebase-admin/firestore': {getFirestore: () => db, Timestamp,
      FieldPath: {documentId: () => '__name__'},
      FieldValue: {serverTimestamp: () => new Timestamp(Date.now()),
        delete: () => 'DELETE'}},
    'firebase-functions/v2/firestore': {
      onDocumentCreated: (_, fn) => fn, onDocumentWritten: (_, fn) => fn},
    'firebase-functions/v2/https': {HttpsError, onCall: (_, fn) => fn},
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname,
    '../lib/attendance_functions.js'), 'utf8'), {
    exports, require: (name) => dependencies[name] ?? require(name), console,
  });
  return {docs, exports, Timestamp, get writes() { return writes; }};
}

test('same request recovers saved sign-in after closure; new request rejects', async () => {
  const f = fixture(), id = 'u1', sid = '01-12345';
  f.docs.set('users/'+id, {role:'student',isActive:true});
  f.docs.set('students/'+id, {studentId:sid});
  f.docs.set('student_ids/'+sid, {uid:id});
  f.docs.set('events/e', {status:'ongoing',attendancePhase:'signInOpen'});
  const request = {auth:{uid:id}, data:{eventId:'e',action:'signIn',
    requestId:'request_1234567890123456'}};
  const first = await f.exports.recordStudentAttendance(request);
  assert.equal(first.success,true);
  const writes = f.writes;
  f.docs.set('events/e', {status:'closed',attendancePhase:'closed'});
  const repeated = await f.exports.recordStudentAttendance(request);
  assert.equal(repeated.success,true);assert.equal(f.writes,writes);
  await assert.rejects(f.exports.recordStudentAttendance({...request,
    data:{...request.data,requestId:'different_1234567890123'}}),
  (e) => e.code === 'already-exists');
});

test('unsaved retry cannot bypass a closed attendance window', async () => {
  const f=fixture();
  f.docs.set('users/u',{role:'student',isActive:true});
  f.docs.set('students/u',{studentId:'S'});
  f.docs.set('student_ids/S',{uid:'u'});
  f.docs.set('events/e',{status:'closed',attendancePhase:'closed'});
  await assert.rejects(f.exports.recordStudentAttendance({auth:{uid:'u'},
    data:{eventId:'e',action:'signIn',requestId:'request_1234567890123456'}}),
  (e)=>e.code==='failed-precondition');
  assert.equal(f.docs.has('events/e/attendance/S'),false);
});

test('active closing lease is not stolen by another worker', async () => {
  const f=fixture();
  f.docs.set('attendanceClosingJobs/e',{state:'pending',owner:'other',
    leaseUntil:new f.Timestamp(Date.now()+60000)});
  await f.exports.resumeEventClosure('e');assert.equal(f.writes,0);
});

test('roster checkpoint creates absences, preserves signatures and skips admins', async () => {
  const f=fixture();
  f.docs.set('events/e',{status:'ongoing',attendancePhase:'finalizing'});
  f.docs.set('attendanceClosingJobs/e',{state:'pending',stage:'roster',
    cursor:'',processed:0,noSignOut:false});
  f.docs.set('users/a',{role:'student',isActive:true});
  f.docs.set('students/a',{studentId:'A'});
  f.docs.set('users/b',{role:'student',isActive:true});
  f.docs.set('students/b',{studentId:'B'});
  f.docs.set('users/admin',{role:'admin',isActive:true});
  f.docs.set('events/e/attendance/A',{uid:'a',studentId:'A',
    timeIn:new f.Timestamp(123),attendanceStatus:'inOnly'});
  // Reconciliation lacks its dependencies here: simulate interruption there.
  await assert.rejects(f.exports.resumeEventClosure('e'));
  assert.equal(f.docs.get('events/e/attendance/A').timeIn.toMillis(),123);
  assert.equal(f.docs.get('events/e/attendance/B').attendanceStatus,'absent');
  const job=f.docs.get('attendanceClosingJobs/e');
  assert.equal(job.stage,'reconcile');assert.equal(job.processed,2);
  assert.equal(job.leaseUntil,null);
  assert.equal(f.docs.get('events/e').status,'closed');
  assert.equal(f.docs.has('events/e/attendance/admin'),false);
});

test('completion is durable and completed jobs do no further writes', async () => {
  const f=fixture();
  f.docs.set('events/e',{status:'closed',attendancePhase:'closed',eventName:'E'});
  f.docs.set('attendanceClosingJobs/e',{state:'pending',stage:'finish',
    cursor:'',processed:2,noSignOut:false});
  await f.exports.resumeEventClosure('e');
  assert.equal(f.docs.get('events/e').attendanceFinalized,true);
  assert.equal(f.docs.get('attendanceClosingJobs/e').state,'completed');
  const writes=f.writes;
  await f.exports.resumeEventClosure('e');assert.equal(f.writes,writes);
});

test('offline rejection cannot overwrite a concurrently completed request', async () => {
  let updates=0;
  const exports={};
  const ref={get:async()=>({exists:true,data:()=>({status:'pending',
    locationIsMocked:true})})};
  const db={runTransaction:async(fn)=>fn({
    get:async()=>({exists:true,get:()=> 'completed'}),
    update:()=>updates++,
  })};
  vm.runInNewContext(fs.readFileSync(path.join(__dirname,
    '../lib/process_offline_attendance.js'),'utf8'),{
    exports, require:(name)=>name==='firebase-admin/firestore'?
      {getFirestore:()=>db,Timestamp:class Timestamp {},
        FieldValue:{serverTimestamp:()=>0}}:
      {onDocumentCreated:(_,fn)=>fn}, console,
  });
  await exports.processOfflineAttendance({data:{ref}});
  assert.equal(updates,0);
});
