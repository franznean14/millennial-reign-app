"use client";
import {useState,useRef,useEffect} from "react";
import {cacheSet,cacheGet,cacheDeleteIfEquals,outboxAcknowledge,outboxReadAll} from "@/lib/offline/store";
import {readVersionedDay,stageVersionedPayload,replayVersionedPayload,pendingVersionedPayloads,sameCachedFieldServiceOwner,type DayState,type VersionedPayload} from "@/lib/db/field-service-contract";
type Scope={state:DayState;workspace:string};
type Draft={hours:string;studies:string[];note:string;revision:string;workspace:string};
type Pending={id:number;payload:VersionedPayload};
const key=(owner:string,workspace:string,day:string)=>`versioned-field-draft-v2:${owner}:${workspace}:${day}`;
export function useVersionedFieldService(owner:string,day:string,enabled:boolean){
 const [base,setBase]=useState<Scope|null>(null);
 const [pending,setPending]=useState<Pending[]>([]);
 const [busy,setBusy]=useState(false);
 const [conflict,setConflict]=useState(false);
 const [message,setMessage]=useState("");

 const active=useRef({owner,day,enabled});active.current={owner,day,enabled};
 const seq=useRef(0);
 const working=useRef(false);
 const isCurrent=(o:string,d:string)=>active.current.owner===o&&active.current.day===d&&active.current.enabled;
 useEffect(()=>{return()=>{seq.current++;}},[owner,day,enabled]);
 async function load(d:string){
   const attempt=++seq.current;
   setBusy(true);setBase(null);setConflict(false);setMessage("");setPending([]);
   try{
     // No cold offline private record access: verify current account and workspace on each load.
     const scope=await readVersionedDay(owner,d);
     const local=await cacheGet<Draft>(key(owner,scope.workspace,d));
     const queue=await pendingVersionedPayloads(owner,scope.workspace,d);
     if(attempt!==seq.current||!isCurrent(owner,d))return null;
     setBase(scope);setPending(queue.filter(x=>typeof x.id==="number").map(x=>({id:x.id!,payload:x.payload})));
     const hasConflict=!!local&&(local.workspace!==scope.workspace||local.revision!==scope.state.revision);
     setConflict(hasConflict);
     if(hasConflict)setMessage("This day changed since your saved draft. Compare the latest record before discarding it.");
     return {scope,local};
   }catch{if(attempt===seq.current&&isCurrent(owner,d))setMessage("No verified day is available. Existing drafts are retained.");return null;}
   finally{if(attempt===seq.current)setBusy(false);}
 }
 function recordDraft(hours:string,studies:string[],note:string){
   if(!enabled||!base||base.state.day!==day||base.state.owner_id!==owner||!base.state.writes_enabled||conflict||working.current)return;
   const d:Draft={hours,studies,note,revision:base.state.revision,workspace:base.workspace};
   void cacheSet(key(owner,base.workspace,day),d).catch(()=>setMessage("Could not retain the local draft. Save before leaving."));
 }
 async function execute(payload:VersionedPayload,id?:number){
   if(working.current||!enabled||!isCurrent(payload.owner,payload.day))return null;
   working.current=true;setBusy(true);setMessage("");
   try{
      if(id===undefined){id=await stageVersionedPayload(payload);setPending(p=>[...p,{id:id!,payload}]);}
      const result=await replayVersionedPayload(id,payload);
      if(!isCurrent(payload.owner,payload.day))return null;
      setBase({state:result.current,workspace:payload.workspace});
      if(result.receipt.outcome==="saved"){
        setPending(p=>p.filter(q=>q.id!==id));setConflict(false);
        // Avoid deleting a second tab's differently revised draft.
        const local=await cacheGet<Draft>(key(payload.owner,payload.workspace,payload.day));
        if(local?.revision===payload.revision&&local.workspace===payload.workspace&&payload.kind==="day"&&local.hours===payload.hours&&JSON.stringify(local.studies)===JSON.stringify(payload.studies)&&(local.note||null)===payload.note)await cacheDeleteIfEquals(key(payload.owner,payload.workspace,payload.day),local);
        setMessage(result.receipt.revision===result.current.revision?"Saved to CONG.":"Saved. A newer change is now displayed.");
        window.dispatchEvent(new CustomEvent("daily-records-changed",{detail:{userId:payload.owner}}));
        return result.current;
      }
      setConflict(true);setMessage(result.receipt.outcome==="linked_studies_locked"?"Linked studies must be changed through their visit. Draft retained.":"This day changed on another device. Your draft remains queued.");
      return null;
   }catch{if(isCurrent(payload.owner,payload.day))setMessage(id===undefined?"Local queue failed; no request was sent.":"Save not confirmed. Original request retained for exact retry.");return null;}
   finally{working.current=false;if(isCurrent(payload.owner,payload.day))setBusy(false);}
 }
 async function save(hours:string,studies:string[],note:string){
   if(!base||base.state.day!==day||!base.state.writes_enabled||conflict||pending.length||working.current)return null;
   if(!/^\d+(?:\.\d+)?$/.test(hours)||Number(hours)>24){setMessage("Enter hours between 0 and 24.");return null;}
   const normalizedNote=note===base.state.record?.note?base.state.record.note:(note.trim()?note:null);
   return await execute({kind:"day",owner,workspace:base.workspace,day,revision:base.state.revision,request:crypto.randomUUID(),hours,studies,note:normalizedNote,remove:Number(hours)===0&&!studies.length&&!normalizedNote});
 }
 async function linked(visit:string,contact:string|null,establishment:string|null,remove:boolean,contactName?:string|null){
   if(!base||base.state.day!==day||!base.state.writes_enabled||conflict||pending.length||working.current)return null;
   return await execute({kind:"visit",owner,workspace:base.workspace,day,revision:base.state.revision,request:crypto.randomUUID(),visit,contact,establishment,remove,contactName});
 }
 async function discard(){
   if(!window.confirm("Discard local draft and queued requests for this day? The server record is not changed."))return null;
   if(!base||!await sameCachedFieldServiceOwner(owner)||!isCurrent(owner,day))return null;
   const scope=await readVersionedDay(owner,day);
   if(scope.workspace!==base.workspace||!isCurrent(owner,day))return null;
   const exact=(await outboxReadAll()).filter(row=>pending.some(p=>p.id===row.id&&row.type==="field_service_versioned"&&row.owner===owner&&JSON.stringify(p.payload)===JSON.stringify(row.payload)));
   if(exact.length!==pending.length||exact.length&&!await outboxAcknowledge(exact))return null;
   const draftKey=key(owner,base.workspace,day),old=await cacheGet<Draft>(draftKey);
   if(old)await cacheDeleteIfEquals(draftKey,old);
   return await load(day);
 }
 return {base,pending,busy,conflict,message,load,recordDraft,save,linked,discard,retry:(p:Pending)=>execute(p.payload,p.id),blocked:busy||!base?.state.writes_enabled||base.state.day!==day||pending.length>0||conflict};
}
