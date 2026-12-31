// A successful HTTP status is not a write receipt. Require exact owner/day
// coverage, no duplicates, and matching values for upserts. Retain an
// unproven batch whole; it remains recoverable rather than "saved".
export type DayKey = { user_id:string; date:string };
type Upsert = DayKey & {hours?:unknown;bible_studies?:unknown;note?:unknown};
export function verifiedDailyReceipt(
  requested:readonly Upsert[], data:unknown, error:unknown, owner:string, upsert:boolean,
): boolean {
  if(error||!Array.isArray(data)||!owner||!requested.length||data.length!==requested.length)return false;
  const key=(row:DayKey)=>row.user_id+":"+row.date;
  const valid=(row:unknown):row is Upsert=>{
    if(!row||typeof row!=="object")return false;
    const r=row as Partial<DayKey>;
    return r.user_id===owner&&typeof r.date==="string"&&/^\d{4}-\d{2}-\d{2}$/.test(r.date);
  };
  if(!requested.every(valid)||!data.every(valid))return false;
  const expected=new Map(requested.map(r=>[key(r),r]));
  const unique=new Set(data.map(key));
  if(expected.size!==requested.length||unique.size!==data.length||unique.size!==expected.size)return false;
  return data.every(rec=>{
    const sent=expected.get(key(rec)); if(!sent)return false;
    if(!upsert)return true;
    // Production whole-day payload has exact numeric hours, ordered studies,
    // and note (possibly null). Older payloads omitting an optional field
    // are checked only for the actual fields sent.
    if("hours" in sent && (typeof rec.hours!=="number"&&typeof rec.hours!=="string"||!Number.isFinite(Number(rec.hours))||Number(rec.hours)!==Number(sent.hours)))return false;
    if("bible_studies" in sent && (!Array.isArray(sent.bible_studies)||!Array.isArray(rec.bible_studies)||JSON.stringify(rec.bible_studies)!==JSON.stringify(sent.bible_studies)))return false;
    return !("note" in sent)||rec.note===sent.note;
  });
}
export function verifiedLinkedReceipt(
  payload:any,data:unknown,error:unknown,owner:string,remove:boolean,
):boolean{
  if(error||!Array.isArray(data)||data.length!==1||!payload?.p_visit_id||!payload?.p_visit_date)return false;
  const answer=data[0];
  if(!answer||answer.visit_id!==payload.p_visit_id||!Object.hasOwn(answer,"daily_record"))return false;
  const rec=answer.daily_record;
  // Missing/null record is not proof of the scoped owner/day. Retain for review.
  if(!rec||rec.user_id!==owner||rec.date!==payload.p_visit_date||!Array.isArray(rec.bible_studies))return false;
  const linked=rec.bible_studies.includes("visit:"+payload.p_visit_id);
  return remove?!linked:linked;
}
