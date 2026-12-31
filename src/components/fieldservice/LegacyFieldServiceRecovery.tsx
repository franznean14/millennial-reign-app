"use client";
import {useEffect,useState} from "react";
import {Button} from "@/components/ui/button";
import {legacyOwnedFieldServiceDrafts,legacyFieldServiceMarkers,legacyFieldServiceQueueCount,fieldServiceRecoveryMarkers,clearReviewedLegacyMarkers,correlatedLegacyLinkedDrafts,requireFreshLegacyDay} from "@/lib/offline/legacy-recovery";
import {outboxAcknowledge} from "@/lib/offline/store";
import {createSupabaseBrowserClient} from "@/lib/supabase/client";
export function LegacyFieldServiceRecovery({owner}:{owner:string}){
 const [open,setOpen]=useState(false);
 const [relevant,setRelevant]=useState(false);
 const [paused,setPaused]=useState(false);
 const [rows,setRows]=useState<Awaited<ReturnType<typeof legacyOwnedFieldServiceDrafts>>>([]);
 const [correlated,setCorrelated]=useState<Awaited<ReturnType<typeof correlatedLegacyLinkedDrafts>>>([]);
 const [markers,setMarkers]=useState<Awaited<ReturnType<typeof fieldServiceRecoveryMarkers>>>([]);
 const [unbound,setUnbound]=useState(0);
 const [status,setStatus]=useState("");
 const key=`field-service-recovery-pause:${owner}`;
 useEffect(()=>{
  let cancelled=false;const wasPaused=localStorage.getItem(key)==="1";setPaused(wasPaused);setOpen(false);setRows([]);setCorrelated([]);setMarkers([]);setUnbound(0);setStatus("");
  const check=async()=>{
    const count=await legacyFieldServiceQueueCount(owner).catch(()=>({owned:0,unbound:0}));
    const hasMarker=Object.keys(localStorage).filter(k=>k.startsWith(`fieldservice:pending:${owner}:`)||k.startsWith(`fieldservice:pending-v1:${owner}:`)).some(k=>{
      try{const m=JSON.parse(localStorage.getItem(k)??"{}");return !!(m.adds?.length||m.deletes?.length);}catch{return true;}
    });
    if(!cancelled)setRelevant(wasPaused||count.owned>0||count.unbound>0||hasMarker);
  };
  void check();
  const changed=()=>void check();window.addEventListener("offline-sync-flushed",changed);window.addEventListener("online",changed);window.addEventListener("field-service-outbox-changed",changed);window.addEventListener("storage",changed);
  return()=>{cancelled=true;window.removeEventListener("offline-sync-flushed",changed);window.removeEventListener("online",changed);window.removeEventListener("field-service-outbox-changed",changed);window.removeEventListener("storage",changed);};
 },[owner,key]);
 async function review(){
  setOpen(true);
  try{
   const exact=await legacyOwnedFieldServiceDrafts(owner);
   const ownMarkers=await fieldServiceRecoveryMarkers(owner);
   const count=await legacyFieldServiceQueueCount(owner);
   const linked=await correlatedLegacyLinkedDrafts(owner);
   setCorrelated(linked);setRows(exact);setMarkers(ownMarkers);setUnbound(count.unbound);setOpen(true);setStatus("");
  }catch{setStatus("Could not verify the recovery inventory. Existing storage is unchanged.");}
 }
 async function exportLocal(){
   try{
   const exact=await legacyOwnedFieldServiceDrafts(owner),linked=await correlatedLegacyLinkedDrafts(owner);
   const freshMarkers=await fieldServiceRecoveryMarkers(owner);
   const count=await legacyFieldServiceQueueCount(owner);
   const payload={owner,exportedAt:new Date().toISOString(),legacyQueue:exact,studyMarkers:freshMarkers,correlatedUnboundLinkedRequests:linked,unboundLinkedCount:count.unbound};
   const url=URL.createObjectURL(new Blob([JSON.stringify(payload,null,2)],{type:"application/json"}));
   const link=document.createElement("a");link.href=url;link.download="CONG-field-service-recovery.json";link.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
   }catch{setStatus("Could not reverify this recovery export. Nothing was removed.");}
 }
 async function reviewed(id:number){
   const row=rows.find(r=>r.id===id);if(!row||!window.confirm("Remove this legacy local request only if you have verified its intended change or no longer need it?"))return;
   const fresh=(await legacyOwnedFieldServiceDrafts(owner)).find(r=>r.id===id);
   if(JSON.stringify(fresh)!==JSON.stringify(row)){setStatus("The queue changed; refresh the recovery inventory.");return;}
   const d=row.payload?.date??row.payload?.p_visit_date;if(d)requireFreshLegacyDay(owner,d);await outboxAcknowledge([fresh!]);await review();
 }
 if(!relevant&&!open&&!paused)return null;
 return <div className="px-4 pt-2 space-y-2 text-sm">
  <Button variant="ghost" size="sm" onClick={()=>void review()}>Review offline drafts</Button>
  {open&&<div className="rounded border p-3 space-y-2">
   <p>Review or export these local requests before changing devices. Requests from an older app version are held for review, not automatically replayed. Compare them with the latest records before saving a replacement.</p>
   <Button variant="outline" onClick={()=>{localStorage.setItem(key,"1");setPaused(true);setStatus("Updated documents in this browser will hold further queued Field Service writes. Already-running older documents must still be closed, and installed app storage reviewed separately.");}}>Pause automatic syncing in this browser</Button>
   {paused&&<Button variant="ghost" onClick={()=>{localStorage.removeItem(key);setPaused(false);setStatus("Updated-browser sync resumed. Older retained requests still require review.");}}>Resume updated-browser syncing</Button>}
   <Button variant="outline" onClick={()=>void exportLocal()}>Export verified owner’s drafts and markers</Button>
   {rows.map(row=><div className="border-t pt-2" key={row.id}>
    <p>{row.type.replace(/_/g," ")} · {row.payload?.date??row.payload?.p_visit_date} · {row.receiptVersion===1?"Pending":"Older draft (review only)"}</p>
    {row.type==="upsert_daily"&&<p>{String(row.payload.hours??0)} h · {(row.payload.bible_studies??[]).join(", ")} · {row.payload.note??""}</p>}
    <Button variant="ghost" onClick={()=>{if(row.id!=null)void reviewed(row.id);}}>Mark reviewed (remove request)</Button>
   </div>)}
   {markers.map(marker=><div key={marker.format+":"+marker.day} className="border-t pt-2">
    <p>{marker.day}: Add {marker.value.adds.join(", ")||"none"}; remove {marker.value.deletes.join(", ")||"none"}</p>
    <Button variant="ghost" onClick={async()=>{if(window.confirm("Remove these exact older study markers only after reviewing their effects?")&&await clearReviewedLegacyMarkers(owner,marker.day,marker.value,createSupabaseBrowserClient(),marker.format))await review();}}>Mark markers reviewed</Button>
   </div>)}
   {correlated.map(row=><div className="border-t pt-2" key={row.id}>
     <p>Correlated older linked request · {row.payload.p_visit_date}</p>
     <p>Exact same-account study marker matched this visit. Ownership is still unbound; export for review only.</p>
     <Button variant="ghost" onClick={async()=>{
       if(row.id==null||!window.confirm("Remove this old linked request only after confirming its intended effect against the server?"))return;
       const fresh=(await correlatedLegacyLinkedDrafts(owner)).find(x=>x.id===row.id);
       if(JSON.stringify(fresh)===JSON.stringify(row)){if(row.payload?.p_visit_date)requireFreshLegacyDay(owner,row.payload.p_visit_date);await outboxAcknowledge([fresh!]);await review();}
     }}>Mark correlated request reviewed</Button>
   </div>)}
   {unbound>correlated.length&&<p>{unbound-correlated.length} older linked/profile request(s) have no uniquely verified owner marker. They remain in storage, are not exported as yours, and need original-account/device review.</p>}
   <Button variant="ghost" onClick={()=>setOpen(false)}>Close recovery review</Button>
  </div>}
  {status&&<p role="status">{status}</p>}
 </div>
}
