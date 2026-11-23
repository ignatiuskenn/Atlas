/* eslint-disable */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
function fixture({legacy=false,inactive=false,mismatch=false,authAdmin=false,missingAuth=false,unmarked=false}={}) {
 const docs = new Map([
  ['users/admin',{role:'admin',isActive:!inactive}],
  ['admins/admin',legacy?{}:{role:mismatch?'superAdmin':'admin',isActive:true}],
  ['students/student',{studentId:'26-12345',accountStatus:unmarked?'active':'deleting',deletionAuditId:'receipt'}],
  ['users/student',{role:'student',isActive:false}],
  ['audit_logs/receipt',{actionType:'studentDeleted',targetUid:'student',studentId:'26-12345',status:'processing'}],
 ]);
 let deleted=0,writes=0,options;
 const snap=ref=>({exists:docs.has(ref.path),get:key=>docs.get(ref.path)?.[key]});
 const db={collection:name=>({doc:id=>({path:name+'/'+id})}),getAll:async(...refs)=>refs.map(snap),
  runTransaction:async()=>{writes++;throw Error('Auth-only deletion must not write Firestore');}};
 class HttpsError extends Error { constructor(code,message){super(message);this.code=code;} }
 const auth={getUser:async()=>{if(missingAuth)throw Object.assign(Error('gone'),{code:'auth/user-not-found'});return {customClaims:{role:authAdmin?'admin':'student'}};},deleteUser:async()=>{deleted++;}};
 const exports={};
 vm.runInNewContext(fs.readFileSync(path.join(__dirname,'../lib/delete_student.js'),'utf8'),{
  exports,console,require:name=>({
   './global_options':{}, './maintenance_access':{assertMaintenanceAvailable:async()=>{},withMaintenanceWrite:async(_,apply)=>apply()},'firebase-admin/auth':{getAuth:()=>auth},
   'firebase-admin/firestore':{getFirestore:()=>db,FieldValue:{}},
   'firebase-functions/v2/https':{HttpsError,onCall:(config,handler)=>{if(config.cpu)options=config;return handler;}},
  }[name]??require(name)),
 });
 return {call:()=>exports.deleteStudentAccount({auth:{uid:'admin'},data:{uid:'student',studentId:'26-12345',deletionAuditId:'receipt'}}),
  get deleted(){return deleted;},get writes(){return writes;},get options(){return options;}};
}
test('registered student Auth deletion performs no Firestore writes',async()=>{
 const f=fixture();const result=await f.call();assert.equal(result.success,true);assert.equal(f.deleted,1);assert.equal(f.writes,0);assert.equal(f.options.cpu,'gcf_gen1');assert.equal(f.options.minInstances,0);
});
test('legacy admin profile uses the active authoritative user role',async()=>{
 const f=fixture({legacy:true});assert.equal((await f.call()).success,true);assert.equal(f.deleted,1);
});
for(const [label,settings]of [['inactive administrator',{inactive:true}],['mismatched profile role',{mismatch:true}],['admin Auth target',{authAdmin:true}],['unmarked target',{unmarked:true}]]){
 test('Auth deletion rejects '+label,async()=>{const f=fixture(settings);await assert.rejects(f.call(),error=>['permission-denied','failed-precondition'].includes(error.code));assert.equal(f.deleted,0);});
}
test('retry after Auth user removal succeeds without repeating deletion',async()=>{
 const f=fixture({missingAuth:true});const result=await f.call();assert.equal(result.success,true);assert.equal(result.alreadyDeleted,true);assert.equal(f.deleted,0);
});
