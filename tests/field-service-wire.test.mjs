import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import ts from "typescript";
const owner="11111111-1111-4111-8111-111111111111";
const other="22222222-2222-4222-8222-222222222222";
const workspace="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const request="bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const day="2026-12-20";
const row={id:"cccccccc-cccc-4ccc-8ccc-cccccccccccc",user_id:owner,date:day,hours:2.125,hours_exact:"2.125",bible_studies:["visit:raw"],note:"latest"};
const base={owner_id:owner,workspace_id:workspace,day,revision:"8",writes_enabled:true,record:row};
const draft={kind:"day",owner,workspace,day,revision:"7",request,hours:"3.125",studies:["visit:raw"],note:null,remove:false};
function fixture(responses=[]){
  const calls=[],removed=[],queued=[],cache=new Map();
  const client={
    auth:{getSession:async()=>({data:{session:{user:{id:owner},access_token:"test-session"}}}),getUser:async()=>({data:{user:{id:owner}}})},
    from:()=>({select:()=>({eq:()=>({single:async()=>({data:{id:owner,congregation_id:workspace,is_congregation_guest:false}})})})}),
    rpc:async(name,args)=>{calls.push({name,args});const response=responses.shift();assert.ok(response,"unexpected RPC "+name);return response;}
  };
  const deps={
    "@/lib/supabase/client":{createSupabaseBrowserClient:()=>client,createOutboxWriteClient:()=>client},
    "@/lib/offline/legacy-recovery":{},
    "@/lib/offline/store":{
      outboxEnqueue:async item=>{queued.push({...item,id:queued.length+1});return queued.length;},
      outboxReadAll:async()=>queued,
      outboxAcknowledge:async rows=>{removed.push(...rows.map(r=>r.id));return true;},
      cacheGet:async key=>cache.get(key)??null,
      cacheSet:async(key,val)=>cache.set(key,val)
    }
  };
  const path=new URL("../src/lib/db/field-service-contract.ts",import.meta.url);
  const code=ts.transpileModule(readFileSync(path,"utf8"),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
  const module={exports:{}};
  Function("require","module","exports","process",code)(name=>{assert.ok(deps[name]);return deps[name];},module,module.exports,{env:{}});
  return {api:module.exports,client,calls,removed,queued,cache};
}
test("wrong owner, missing record, invalid revision, malformed hour wire fail closed",()=>{
 const {api}=fixture();
 for(const value of [{...base,owner_id:other},{...base,record:{...row,user_id:other}},{...base,record:undefined},{...base,revision:"1e3"},{...base,record:{...row,hours_exact:"NaN"}}]){
  assert.throws(()=>api.parseDayState(value,owner,day));
 }
});
test("disabled capability never sends a write",async()=>{
 const f=fixture([{data:{...base,writes_enabled:false}}]);
 await assert.rejects(f.api.sendVersionedPayload(draft,f.client),/not available/);
 assert.deepEqual(f.calls.map(c=>c.name),["read_field_service_day"]);
});
test("conflict retains immutable queue and exact reviewed base",async()=>{
 const f=fixture([{data:base},{data:{...base,outcome:"conflict"}},{data:base}]);
 const id=await f.api.stageVersionedPayload(draft);
 const result=await f.api.replayVersionedPayload(id,draft,f.client);
 assert.equal(result.receipt.outcome,"conflict");
 assert.deepEqual(f.removed,[]);
 assert.deepEqual(f.queued[0].payload,draft);
 assert.deepEqual(f.calls[1].args,{p_day:day,p_workspace:workspace,p_revision:"7",p_request_id:request,p_remove:false,p_hours:"3.125",p_studies:["visit:raw"],p_note:null});
});
test("historical saved receipt acknowledges immutable request but latest read renders",async()=>{
 const latest={...base,revision:"10",record:{...row,note:"new server edit"}};
 const f=fixture([{data:base},{data:{...base,outcome:"saved"}},{data:latest}]);
 const id=await f.api.stageVersionedPayload(draft);
 const result=await f.api.replayVersionedPayload(id,draft,f.client);
 assert.equal(result.receipt.revision,"8");assert.equal(result.current.revision,"10");
 assert.equal(result.current.record.note,"new server edit");
 assert.deepEqual(f.removed,[1]);
});
test("lost response or failed fresh read never acknowledges",async()=>{
 for(const responses of [[{data:base},{error:{code:"NETWORK"}}],[{data:base},{data:{...base,outcome:"saved"}},{error:{code:"NETWORK"}}]]){
  const f=fixture(responses);
  const id=await f.api.stageVersionedPayload(draft);
  await assert.rejects(f.api.replayVersionedPayload(id,draft,f.client));
  assert.deepEqual(f.removed,[]);
 }
});
test("linked typed name uses atomic contact+visit contract and verifies exact visit receipt",async()=>{
 const visit="dddddddd-dddd-4ddd-8ddd-dddddddddddd";
 const contact="eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee";
 const v={kind:"visit",owner,workspace,day,revision:"7",request,visit,contact,establishment:null,remove:false,contactName:"Synthetic Study"};
 const f=fixture([{data:base},{data:{...base,outcome:"saved",visit_id:visit}},{data:base}]);
 const id=await f.api.stageVersionedPayload(v);
 await f.api.replayVersionedPayload(id,v,f.client);
 assert.equal(f.calls[1].name,"write_field_service_visit");
 assert.equal(f.calls[1].args.p_contact_name,"Synthetic Study");assert.equal(f.calls[1].args.p_contact_id,contact);
 assert.deepEqual(f.removed,[1]);
 const wrong=fixture([{data:base},{data:{...base,outcome:"saved",visit_id:other}}]);
 const wrongId=await wrong.api.stageVersionedPayload(v);
 await assert.rejects(wrong.api.replayVersionedPayload(wrongId,v,wrong.client),/linked study receipt/);
 assert.deepEqual(wrong.removed,[]);
});

test("versioned outbox requires exact immutable request and owner",async()=>{
 const f=fixture();
 const id=await f.api.stageVersionedPayload(draft);
 await assert.rejects(f.api.replayVersionedPayload(id,{...draft,hours:"4"},f.client),/Exact staged/);
 assert.deepEqual(f.calls,[]);assert.deepEqual(f.removed,[]);
 assert.equal((await f.api.pendingVersionedPayloads(owner,workspace,day)).length,1);
 assert.equal((await f.api.pendingVersionedPayloads(owner,other,day)).length,0);
});
