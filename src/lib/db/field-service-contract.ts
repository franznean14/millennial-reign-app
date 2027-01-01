/** Staged-only versioned transport. No legacy fallback once configured. */
import { createSupabaseBrowserClient, createOutboxWriteClient } from "@/lib/supabase/client";
import { outboxEnqueue, outboxReadAll, outboxAcknowledge, cacheGet, cacheSet } from "@/lib/offline/store";
export const VERSIONED_FIELD_SERVICE = process.env.NEXT_PUBLIC_CONG_VERSIONED_FIELD_SERVICE === "1";
export type VersionedRecord = { id:string; user_id:string; date:string; hours:number; hours_exact:string; bible_studies:string[]; note:string|null };
export type DayState = {owner_id:string; workspace_id:string; day:string; revision:string; writes_enabled:boolean; record:VersionedRecord|null;outcome?:"saved"|"conflict"|"linked_studies_locked";visit_id?:string};
export type DayPayload = {kind:"day";owner:string;workspace:string;day:string;revision:string;request:string;hours:string;studies:string[];note:string|null;remove:boolean};
export type VisitPayload = {kind:"visit";owner:string;workspace:string;day:string;revision:string;request:string;visit:string;contact:string|null;establishment:string|null;remove:boolean;contactName?:string|null};
export type VersionedPayload = DayPayload|VisitPayload;
export function isLinkedStudy(study:string):boolean{return /^(visit|contact|householder):/i.test(study);}
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const date=/^\d{4}-\d{2}-\d{2}$/;
const revision=/^(0|[1-9]\d{0,18})$/;
const decimal=/^(?:\d+)(?:\.\d+)?$/;
export function parseDayState(value:unknown, owner:string, day:string, write=false, workspace?:string):DayState{
  const v=value as DayState;
  if(!v||v.owner_id!==owner||!uuid.test(v.workspace_id)||(workspace!==undefined&&v.workspace_id!==workspace)||v.day!==day||typeof v.revision!=="string"||!revision.test(v.revision)||typeof v.writes_enabled!=="boolean"||!("record" in v))throw new Error("Unexpected record scope");
  if(write?!["saved","conflict","linked_studies_locked"].includes(v.outcome??""):v.outcome!==undefined)throw new Error("Unexpected save receipt");
  if(v.record!==null){
    const r=v.record;
    if(!r||!uuid.test(r.id)||r.user_id!==owner||r.date!==day||typeof r.hours!=="number"||!Number.isFinite(r.hours)||typeof r.hours_exact!=="string"||!decimal.test(r.hours_exact)||!Array.isArray(r.bible_studies)||!r.bible_studies.every(s=>typeof s==="string")||(r.note!==null&&typeof r.note!=="string"))throw new Error("Unexpected record data");
  }
  return v;
}
type Client = ReturnType<typeof createSupabaseBrowserClient>;
export class FieldServiceScopeError extends Error{}
export async function sameCachedFieldServiceOwner(owner:string,client=createSupabaseBrowserClient()):Promise<boolean>{
  const {data,error}=await client.auth.getSession();
  return !error&&data.session?.user.id===owner;
}
async function bindFieldService(client:Client,owner:string){
  const sessionResult=await client.auth.getSession();
  const session=sessionResult.data?.session;
  if(sessionResult.error||session?.user.id!==owner||!session.access_token)throw new FieldServiceScopeError("Verify the original account.");
  const token=session.access_token;
  const verified=await client.auth.getUser(token);
  if(verified.error||verified.data.user?.id!==owner)throw new FieldServiceScopeError("Verify the original account.");
  const writer=createOutboxWriteClient(token);
  async function assertCurrent(){
    const current=await client.auth.getSession();
    if(current.error||current.data.session?.user.id!==owner||current.data.session?.access_token!==token)throw new FieldServiceScopeError("Account or session changed.");
  }
  async function workspace(){
    await assertCurrent();
    const profile=await writer.from("profiles").select("id,congregation_id,is_congregation_guest").eq("id",owner).single();
    if(profile.error||profile.data?.id!==owner||profile.data?.is_congregation_guest!==false||!uuid.test(profile.data?.congregation_id??""))throw new FieldServiceScopeError("Current membership could not be verified.");
    await assertCurrent();
    return String(profile.data.congregation_id);
  }
  return {writer,workspace,assertCurrent};
}
type Bound=Awaited<ReturnType<typeof bindFieldService>>;
/** Account-scoped nonsecret capability. No record data requested here.
 * Missing RPC before the additive migration is a normal legacy app state.
 * Unknown network state never authorizes queued replay.
 */
export async function fieldServicePilotEnabled(owner:string,client=createSupabaseBrowserClient()):Promise<boolean|null>{
  const cacheKey=`field-service-pilot:${owner}`;
  try{
    const bound=await bindFieldService(client,owner);
    const result=await bound.writer.rpc("field_service_pilot_enabled");
    await bound.assertCurrent();
    if(result.error){
      if(result.error.code==="PGRST202"||result.error.code==="42883"){
        if(await cacheGet<boolean>(cacheKey)===true)return null;
        await cacheSet(cacheKey,false);return false;
      }
      return null;
    }
    if(typeof result.data!=="boolean")return null;
    // Protection is sticky on the device. A paused or temporarily missing API never authorizes old writes.
    if(!result.data&&await cacheGet<boolean>(cacheKey)===true)return null;
    await cacheSet(cacheKey,result.data);
    return result.data;
  }catch{return null;}
}
export async function knownFieldServicePilot(owner:string):Promise<boolean|null>{
  return await cacheGet<boolean>(`field-service-pilot:${owner}`).catch(()=>null);
}
export {legacyFieldServiceQueueCount,legacyOwnedFieldServiceDrafts,legacyFieldServiceMarkers,clearReviewedLegacyMarkers,correlatedLegacyLinkedDrafts} from "@/lib/offline/legacy-recovery";
async function readBoundVersionedDay(owner:string,day:string,bound:Bound):Promise<{state:DayState;workspace:string}>{
  if(!uuid.test(owner)||!date.test(day))throw new Error("Invalid day");
  const workspace=await bound.workspace();
  const {data,error}=await bound.writer.rpc("read_field_service_day",{p_day:day,p_workspace:workspace});
  if(error)throw new Error("Versioned Field Service is not available.");
  const state=parseDayState(data,owner,day,false,workspace);
  if(await bound.workspace()!==workspace)throw new FieldServiceScopeError("Account changed during read");
  return {state,workspace};
}
export async function readVersionedDay(owner:string,day:string,client=createSupabaseBrowserClient()){
  return readBoundVersionedDay(owner,day,await bindFieldService(client,owner));
}
export function validatePayload(p:VersionedPayload):boolean{
  if(!p||!uuid.test(p.owner)||!uuid.test(p.workspace)||!date.test(p.day)||!revision.test(p.revision)||!uuid.test(p.request)||typeof p.remove!=="boolean")return false;
  if(p.kind==="day")return typeof p.hours==="string"&&decimal.test(p.hours)&&Number(p.hours)>=0&&Number(p.hours)<=24&&Array.isArray(p.studies)&&p.studies.every(s=>typeof s==="string")&&(p.note===null||typeof p.note==="string");
  return p.kind==="visit"&&uuid.test(p.visit)&&(p.remove?p.contact===null&&p.establishment===null:uuid.test(p.contact??"")&&(p.establishment===null||uuid.test(p.establishment)))&&(!p.contactName||(!p.remove&&p.establishment===null&&p.contactName.trim().length>0&&p.contactName.trim().length<=200));
}
export async function sendVersionedPayload(p:VersionedPayload,client=createSupabaseBrowserClient()):Promise<{receipt:DayState;current:DayState}>{
  if(!validatePayload(p))throw new Error("Invalid Field Service draft");
  const bound=await bindFieldService(client,p.owner);
  const {state,workspace}=await readBoundVersionedDay(p.owner,p.day,bound);
  if(workspace!==p.workspace||!state.writes_enabled)throw new Error("Safe Field Service writes are not available.");
  const common={p_day:p.day,p_workspace:p.workspace,p_revision:p.revision,p_request_id:p.request,p_remove:p.remove};
  await bound.assertCurrent();
  const response=p.kind==="day"?await bound.writer.rpc("write_field_service_day",{...common,p_hours:p.hours,p_studies:p.studies,p_note:p.note}):
    await bound.writer.rpc("write_field_service_visit",{...common,p_visit_id:p.visit,p_contact_id:p.contact,p_establishment_id:p.establishment,p_contact_name:p.contactName??null});
  if(response.error)throw new Error("Save was not confirmed. Retry the original request.");
  const receipt=parseDayState(response.data,p.owner,p.day,true,p.workspace);
  if(p.kind==="visit"&&receipt.outcome==="saved"&&receipt.visit_id!==p.visit)throw new Error("Unexpected linked study receipt");
  const current=await readBoundVersionedDay(p.owner,p.day,bound);
  if(current.workspace!==p.workspace)throw new Error("Account changed during save");
  await bound.assertCurrent();
  return {receipt,current:current.state};
}
export async function stageVersionedPayload(p:VersionedPayload):Promise<number>{
  if(!validatePayload(p))throw new Error("Invalid draft");
  return await outboxEnqueue({type:"field_service_versioned",owner:p.owner,payload:p});
}
export async function pendingVersionedPayloads(owner:string,workspace:string,day?:string){
  return (await outboxReadAll()).filter(item=>item.type==="field_service_versioned"&&item.owner===owner&&item.payload?.owner===owner&&item.payload?.workspace===workspace&&(!day||item.payload?.day===day)&&validatePayload(item.payload));
}
export async function replayVersionedPayload(id:number,p:VersionedPayload,client=createSupabaseBrowserClient()){
  const exact=(await outboxReadAll()).find(item=>item.id===id);
  if(!exact||exact.type!=="field_service_versioned"||exact.owner!==p.owner||JSON.stringify(exact.payload)!==JSON.stringify(p))throw new Error("Exact staged request is no longer available.");
  const result=await sendVersionedPayload(p,client);
  // Only an exact verified saved receipt allows removal; conflicts stay for review.
  if(result.receipt.outcome==="saved"&&(!await sameCachedFieldServiceOwner(p.owner,client)||!await outboxAcknowledge([exact])))throw new Error("Saved receipt could not be acknowledged; review the original queue.");
  return result;
}
