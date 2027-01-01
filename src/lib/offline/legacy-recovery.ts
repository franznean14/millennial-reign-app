"use client";
// Local recovery only; requires no Field Service RPC, migration or capability.
import {createSupabaseBrowserClient} from "@/lib/supabase/client";
import {outboxReadAll,cacheGet,cacheSetManyIfOutboxEmpty} from "./store";
type Client=ReturnType<typeof createSupabaseBrowserClient>;
class FieldServiceScopeError extends Error{}
const date=/^\d{4}-\d{2}-\d{2}$/;
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export async function legacyFieldServiceQueueCount(owner:string):Promise<{owned:number;unbound:number}>{
  const rows=await outboxReadAll();
  let owned=0,unbound=0;
  for(const r of rows){
    if(r.type==="upsert_daily"||r.type==="delete_daily"){if(r.payload?.user_id===owner)owned++;continue;}
    if(r.type==="upsert_profile"){if(r.owner===owner)owned++;else if(!r.owner)unbound++;continue;}
    if(r.type==="add_bible_study_with_visit"||r.type==="delete_bible_study_with_visit"){
      if(r.owner===owner)owned++;else if(!r.owner)unbound++;
    }
  }
  return {owned,unbound};
}
export async function legacyOwnedFieldServiceDrafts(owner:string,day?:string,client=createSupabaseBrowserClient()){
  const auth=await client.auth.getUser();
  if(auth.error||auth.data.user?.id!==owner)throw new Error("Verify the account before reviewing drafts.");
  const rows=(await outboxReadAll()).filter(r=>{
    if(r.type==="upsert_daily"||r.type==="delete_daily")return r.payload?.user_id===owner&&(!day||r.payload?.date===day);
    if(r.type==="upsert_profile")return r.owner===owner&&!day;
    if(r.type==="add_bible_study_with_visit"||r.type==="delete_bible_study_with_visit")return r.owner===owner&&(!day||r.payload?.p_visit_date===day);
    return false;
  });
  const after=await client.auth.getUser();
  if(after.error||after.data.user?.id!==owner)throw new Error("Account changed during draft review.");
  return rows;
}
export async function legacyFieldServiceMarkers(owner:string,day:string,client=createSupabaseBrowserClient(),format:"legacy"|"receipt-safe"="legacy"):Promise<{adds:string[];deletes:string[]}|null>{
  const auth=await client.auth.getUser();
  if(auth.error||auth.data.user?.id!==owner||!date.test(day))throw new Error("Verify the account before reviewing study changes.");
  const raw=localStorage.getItem(`fieldservice:${format==="legacy"?"pending":"pending-v1"}:${owner}:${day}`);
  if(!raw)return null;
  const parsed=JSON.parse(raw);
  if(!Array.isArray(parsed?.adds)||!Array.isArray(parsed?.deletes)||![...parsed.adds,...parsed.deletes].every(x=>typeof x==="string"))throw new Error("Unreadable legacy study changes; retained without replay.");
  return {adds:parsed.adds,deletes:parsed.deletes};
}
/** Correlate historical ownerless linked requests to exact local markers.
 * A unique same-account/day/visit marker is recovery evidence only; never
 * stamps the unknown request with owner or revision, and never auto-replays.
 */
export async function correlatedLegacyLinkedDrafts(owner:string,client=createSupabaseBrowserClient()){
  const auth=await client.auth.getUser();
  if(auth.error||auth.data.user?.id!==owner)throw new FieldServiceScopeError("Verify the original account.");
  const rows=(await outboxReadAll()).filter(r=>!r.owner&&(r.type==="add_bible_study_with_visit"||r.type==="delete_bible_study_with_visit"));
  const candidates=[];
  for(const r of rows){
    const day=r.payload?.p_visit_date,visit=r.payload?.p_visit_id;
    if(typeof day!=="string"||!date.test(day)||typeof visit!=="string"||!uuid.test(visit))continue;
    const ref="visit:"+visit;
    const matchKeys=Object.keys(localStorage).filter(k=>k.startsWith("fieldservice:pending:")&&k.endsWith(":"+day)).filter(k=>{
      try{const marker=JSON.parse(localStorage.getItem(k)??"{}");return (r.type==="add_bible_study_with_visit"?marker.adds:marker.deletes)?.includes(ref)===true;}catch{return false;}
    });
    if(matchKeys.length===1&&matchKeys[0]===`fieldservice:pending:${owner}:${day}`)candidates.push(r);
  }
  const after=await client.auth.getUser();
  if(after.error||after.data.user?.id!==owner)throw new FieldServiceScopeError("Account changed while reviewing older drafts.");
  return candidates;
}
export async function clearReviewedLegacyMarkers(owner:string,day:string,reviewed:{adds:string[];deletes:string[]},client=createSupabaseBrowserClient(),format:"legacy"|"receipt-safe"="legacy"):Promise<boolean>{
  const value=await legacyFieldServiceMarkers(owner,day,client,format);
  if(JSON.stringify(value)!==JSON.stringify(reviewed))return false;
  // Local marker is not a version; removing it requires explicit review.
  requireFreshLegacyDay(owner,day);localStorage.removeItem(`fieldservice:${format==="legacy"?"pending":"pending-v1"}:${owner}:${day}`);window.dispatchEvent(new CustomEvent("field-service-outbox-changed"));return true;
}

export async function fieldServiceRecoveryMarkers(owner:string,client=createSupabaseBrowserClient()){
  const result:Array<{day:string;format:"legacy"|"receipt-safe";value:{adds:string[];deletes:string[]}}>=[];
  for(const format of ["legacy","receipt-safe"] as const){
    const prefix=`fieldservice:${format==="legacy"?"pending":"pending-v1"}:${owner}:`;
    for(const name of Object.keys(localStorage).filter(k=>k.startsWith(prefix))){
      const day=name.slice(prefix.length);
      const value=await legacyFieldServiceMarkers(owner,day,client,format);
      if(value&&(value.adds.length||value.deletes.length))result.push({day,format,value});
    }
  }
  return result;
}

const refreshKey=(owner:string,day:string)=>`field-service-recovery-refresh:${owner}:${day}`;
export function requireFreshLegacyDay(owner:string,day:string){
  if(!date.test(day))return;
  localStorage.setItem(refreshKey(owner,day),"1");
  window.dispatchEvent(new CustomEvent("field-service-outbox-changed"));
}
export async function legacyDayStatus(owner:string,day:string,protectedOwner=false):Promise<"historical"|"refresh"|"ready">{
  const queue=await outboxReadAll();
  const historical=queue.some(r=>{
    if(!protectedOwner&&r.receiptVersion===1)return false;
    if(r.type==="upsert_daily"||r.type==="delete_daily")return r.payload?.user_id===owner&&r.payload?.date===day;
    if(r.type==="add_bible_study_with_visit"||r.type==="delete_bible_study_with_visit")return (!r.owner||r.owner===owner)&&r.payload?.p_visit_date===day;
    return false;
  });
  const raw=localStorage.getItem(`fieldservice:pending:${owner}:${day}`);
  let marker=false;
  if(raw){try{const parsed=JSON.parse(raw);marker=!!(parsed.adds?.length||parsed.deletes?.length);}catch{marker=true;}}
  if(protectedOwner){const rawV1=localStorage.getItem(`fieldservice:pending-v1:${owner}:${day}`);if(rawV1){try{const parsed=JSON.parse(rawV1);marker ||= !!(parsed.adds?.length||parsed.deletes?.length);}catch{marker=true;}}}
  if(historical||marker)return "historical";
  return localStorage.getItem(refreshKey(owner,day))==="1"?"refresh":"ready";
}
export async function refreshReviewedLegacyDay(owner:string,day:string,client=createSupabaseBrowserClient()){
  if(await legacyDayStatus(owner,day)==="historical")throw new Error("Review the retained drafts first.");
  const auth=await client.auth.getUser();
  if(auth.error||auth.data.user?.id!==owner)throw new Error("Verify the original account.");
  const {data,error}=await client.from("daily_records").select("id,user_id,date,hours,bible_studies,note").eq("user_id",owner).eq("date",day).maybeSingle();
  if(error||data&&(data.user_id!==owner||data.date!==day))throw new Error("Could not verify the latest day.");
  const after=await client.auth.getUser();
  if(after.error||after.data.user?.id!==owner)throw new Error("Account changed during refresh.");
  const monthKey=`daily:${owner}:month:${day.slice(0,7)}`,month=(await cacheGet<any[]>(monthKey))??[];
  const next=month.filter(r=>r.date!==day);if(data)next.push(data);
  // The existing main helper serializes across both stores; no optimistic
  // pending record can be overwritten by this snapshot refresh.
  if(!await cacheSetManyIfOutboxEmpty([[`daily:${owner}:${day}`,data??null],[monthKey,next.sort((a,b)=>a.date.localeCompare(b.date))]]))
    throw new Error("Finish reviewing queued writes before refreshing this record.");
  if(await legacyDayStatus(owner,day)==="historical")throw new Error("An older draft appeared while refreshing; review again.");
  localStorage.removeItem(refreshKey(owner,day));window.dispatchEvent(new CustomEvent("field-service-outbox-changed"));
  return data??null;
}
