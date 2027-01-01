"use client";
import {useEffect,useRef,useState} from "react";
import {Button} from "@/components/ui/button";
import {Input} from "@/components/ui/input";
import {Textarea} from "@/components/ui/textarea";
import {createSupabaseBrowserClient} from "@/lib/supabase/client";
import {cacheGet,cacheSet,cacheDelete,outboxRemove} from "@/lib/offline/store";
import {
  readVersionedDay,stageVersionedPayload,replayVersionedPayload,pendingVersionedPayloads,isLinkedStudy,
  type DayState,type VersionedPayload,type DayPayload
} from "@/lib/db/field-service-contract";
type Draft={hours:string;studies:string[];note:string;revision:string;workspace:string};
type Contact={id:string;name:string;establishment_id:string|null};
type Pending={id:number;payload:VersionedPayload};
function today(){const d=new Date();return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}`;}
function asDraft(state:DayState,workspace:string):Draft{return {hours:state.record?.hours_exact??"0",studies:state.record?.bible_studies??[],note:state.record?.note??"",revision:state.revision,workspace};}
function same(a:Draft,b:Draft){return JSON.stringify(a)===JSON.stringify(b);}
function key(owner:string,day:string){return `field-versioned-draft:${owner}:${day}`;}
export default function VersionedFieldServiceForm({userId,isOpen=true}:{userId:string;isOpen?:boolean}){
  const [day,setDay]=useState(today);
  const [base,setBase]=useState<DayState|null>(null);
  const [draft,setDraft]=useState<Draft|null>(null);
  const [busy,setBusy]=useState(false);
  const [message,setMessage]=useState("");
  const [pending,setPending]=useState<Pending[]>([]);
  const [conflict,setConflict]=useState(false);
  const [newStudy,setNewStudy]=useState("");
  const [contacts,setContacts]=useState<Contact[]>([]);
  const [contact,setContact]=useState("");
  const generation=useRef(0);
  const busyRef=useRef(false);
  const current=useRef({userId,day,isOpen});current.current={userId,day,isOpen};
  function still(owner:string,date:string){const c=current.current;return c.userId===owner&&c.day===date&&c.isOpen;}
  const dirty=!!(base&&draft&&!same(draft,asDraft(base,draft.workspace)));
  const canEdit=!!base?.writes_enabled&&!busy&&!pending.length&&!conflict;
  async function load(){
    const attempt=++generation.current;setBase(null);setDraft(null);setPending([]);setConflict(false);setMessage("");setBusy(true);
    try{
      const {state,workspace}=await readVersionedDay(userId,day);
      const old=await cacheGet<Draft>(key(userId,day));
      const queue=await pendingVersionedPayloads(userId,workspace,day);
      if(generation.current!==attempt||!still(userId,day))return;
      setBase(state);setDraft(old??asDraft(state,workspace));
      setPending(queue.filter(q=>typeof q.id==="number").map(q=>({id:q.id!,payload:q.payload})));
      if(old&&(old.revision!==state.revision||old.workspace!==workspace)){setConflict(true);setMessage("This day changed since your local draft. Review before discarding it.");}
      if(queue.some(q=>q.payload.workspace!==workspace)){setConflict(true);setMessage("A queued draft belongs to another workspace. It was retained, not replayed.");}
      const client=createSupabaseBrowserClient();
      const own=await client.from("householders").select("id,name,establishment_id").eq("publisher_id",userId).eq("congregation_id",workspace).eq("is_deleted",false).eq("is_archived",false).is("establishment_id",null).order("name");
      const [enabled,participant]=await Promise.all([client.rpc("is_business_enabled"),client.rpc("is_business_participant")]);
      const shared=enabled.data===true&&participant.data===true ? await client.from("householders").select("id,name,establishment_id").eq("congregation_id",workspace).eq("is_deleted",false).eq("is_archived",false).not("establishment_id","is",null).order("name") : {data:[]};
      const auth=await client.auth.getUser();
      if(generation.current===attempt&&still(userId,day)&&auth.data.user?.id===userId)setContacts([...own.data??[],...shared.data??[]]);
    }catch{if(generation.current===attempt&&still(userId,day))setMessage("Could not verify this day. No write was attempted.");}
    finally{if(generation.current===attempt)setBusy(false);}
  }
  useEffect(()=>{if(isOpen)void load();return()=>{generation.current++;};},[userId,day,isOpen]);
  // Persist each explicit edit as a draft, not as an automatically replayable
  // write. A drawer close or browser reload cannot lose the reviewed revision.
  function edit(next:Draft){
    if(!canEdit)return;
    setDraft(next);
    void cacheSet(key(userId,day),next).catch(()=>setMessage("Local draft storage failed; save before closing."));
  }
  async function submit(payload:VersionedPayload,existingID?:number){
    if(busyRef.current)return;
    busyRef.current=true;setBusy(true);setMessage("");
    let id=existingID;
    try{
      if(id===undefined){id=await stageVersionedPayload(payload);setPending(p=>[...p,{id:id!,payload}]);}
      const result=await replayVersionedPayload(id,payload);
      if(!still(payload.owner,payload.day))return;
      setBase(result.current);
      if(result.receipt.outcome==="saved"){
        // A queued payload must be cleared only after exact receipt; use fresh
        // read, not historical receipt, in case another device has since edited.
        setPending(p=>p.filter(q=>q.id!==id));
        await cacheDelete(key(payload.owner,payload.day));
        setDraft(asDraft(result.current,payload.workspace));setConflict(false);
        setMessage(result.receipt.revision===result.current.revision?"Saved to CONG.":"Saved. A more recent change is now displayed.");
        window.dispatchEvent(new CustomEvent("daily-records-changed",{detail:{userId:payload.owner}}));
      } else {setConflict(true);setMessage("The record changed. The original draft is retained; no overwrite occurred.");}
    }catch{
      if(still(payload.owner,payload.day))setMessage(id===undefined?"Draft could not be safely queued. No write was attempted.":"Save not confirmed. Your exact request remains queued for retry.");
    }finally{busyRef.current=false;if(still(payload.owner,payload.day))setBusy(false);}
  }
  function save(){
    if(!base||!draft||!canEdit||!dirty||draft.revision!==base.revision)return;
    if(!/^\d+(?:\.\d+)?$/.test(draft.hours)||Number(draft.hours)>24){setMessage("Enter hours between 0 and 24.");return;}
    const note=draft.note.trim()?draft.note:null;
    const remove=Number(draft.hours)===0&&!draft.studies.length&&!note;
    const payload:DayPayload={kind:"day",owner:userId,workspace:draft.workspace,day,revision:draft.revision,request:crypto.randomUUID(),hours:draft.hours,studies:draft.studies,note,remove};
    void submit(payload);
  }
  function studyVisit(remove:boolean,visit?:string){
    if(!base||!draft||!canEdit||dirty)return;
    const selected=contacts.find(c=>c.id===contact);
    if(!remove&&!selected)return;
    void submit({kind:"visit",owner:userId,workspace:draft.workspace,day,revision:draft.revision,request:crypto.randomUUID(),visit:remove?visit!:crypto.randomUUID(),contact:remove?null:selected!.id,establishment:remove?null:selected!.establishment_id,remove});
  }
  async function discard(){
    if(!base||!draft)return;
    if(!window.confirm("Discard the selected day's local draft and queued attempts? Saved server records are not changed."))return;
    for(const item of pending){await outboxRemove(item.id);}
    await cacheDelete(key(userId,day));void load();
  }
  return <div className="p-4 space-y-4">
    <div className="text-center"><h2 className="font-semibold text-lg">Field Service</h2><p className="text-sm text-muted-foreground">Record your daily activity. Save explicitly to sync across devices.</p></div>
    <Input type="date" aria-label="Record date" value={day} disabled={busy} onChange={e=>e.target.value&&setDay(e.target.value)}/>
    {(!base||!draft)?<div role="status" className="text-sm text-muted-foreground">{busy?"Loading record…":message||"Record not loaded."}</div>:<>
      {!base.writes_enabled&&<p className="text-sm text-muted-foreground">Read-only until safe sync is available.</p>}
      <div className="space-y-2"><label htmlFor="versioned-hours" className="font-medium">Hours</label><Input id="versioned-hours" type="text" inputMode="decimal" disabled={!canEdit} value={draft.hours} onChange={e=>edit({...draft,hours:e.target.value})}/></div>
      <div className="space-y-2">
        <label className="font-medium">Bible studies</label>
        <div className="flex flex-wrap gap-2">{draft.studies.map((study,i)=><span key={i} className="rounded-full border px-3 py-2 text-xs inline-flex gap-1 items-center">
          {isLinkedStudy(study)?study.startsWith("visit:")?`Linked visit ${i+1}`:`Linked study ${i+1}`:study||`Study ${i+1}`}
          <Button variant="ghost" size="sm" disabled={!canEdit||(isLinkedStudy(study)&&(!study.startsWith("visit:")||dirty))} onClick={()=>isLinkedStudy(study)?studyVisit(true,study.slice(6)):edit({...draft,studies:draft.studies.filter((_,j)=>j!==i)})}>×</Button>
        </span>)}</div>
        <div className="flex gap-2"><Input value={newStudy} disabled={!canEdit} onChange={e=>setNewStudy(e.target.value)} placeholder="Plain name" onKeyDown={e=>{if(e.key==="Enter"){e.preventDefault();if(newStudy.trim()&&!isLinkedStudy(newStudy.trim())){edit({...draft,studies:[...draft.studies,newStudy.trim()]});setNewStudy("");}}}}/><Button disabled={!canEdit||!newStudy.trim()||isLinkedStudy(newStudy.trim())} onClick={()=>{edit({...draft,studies:[...draft.studies,newStudy.trim()]});setNewStudy("");}}>Add</Button></div>
        <div className="flex gap-2"><select aria-label="Existing contact" className="rounded border bg-background flex-1 min-w-0" value={contact} disabled={!canEdit||dirty} onChange={e=>setContact(e.target.value)}><option value="">Link existing contact</option>{contacts.map(c=><option key={c.id} value={c.id}>{c.name}</option>)}</select><Button disabled={!canEdit||dirty||!contact} onClick={()=>studyVisit(false)}>Log visit</Button></div>
      </div>
      <div className="space-y-2"><label htmlFor="versioned-note" className="font-medium">Note</label><Textarea id="versioned-note" disabled={!canEdit} value={draft.note} onChange={e=>edit({...draft,note:e.target.value})}/></div>
      {conflict&&<div className="border rounded p-2 text-sm"><strong>Latest saved record</strong><p>{base.record?.hours_exact??"0"} h • {base.record?.bible_studies.length??0} studies</p><p>{base.record?.note??""}</p><Button variant="outline" disabled={busy} onClick={()=>void discard()}>Discard draft and use latest</Button></div>}
      {pending.map(item=><div key={item.id} className="flex gap-2 items-center text-sm"><span className="flex-1">Queued {item.payload.kind==="visit"?"linked study":"record"} · {item.payload.day}</span><Button size="sm" disabled={busy||conflict||!base.writes_enabled} onClick={()=>void submit(item.payload,item.id)}>Retry exact save</Button></div>)}
      <Button className="w-full" disabled={!canEdit||!dirty} onClick={save}>Save record</Button>
      {!!dirty&&!conflict&&!pending.length&&<Button variant="outline" onClick={()=>void discard()}>Discard edits</Button>}
      <p className="text-sm" role="status">{message}</p>
    </>}
  </div>;
}
