"use client";
import {Button} from "@/components/ui/button";
import {useVersionedFieldService} from "@/lib/hooks/use-versioned-field-service";
import type {DayState} from "@/lib/db/field-service-contract";
export function VersionedFieldServiceControls({controller,dirty,readOnly,onSave,onApply}:{controller:ReturnType<typeof useVersionedFieldService>;dirty:boolean;readOnly:boolean;onSave:()=>void;onApply:(s:DayState)=>void}){
 const v=controller;
 return <div className="space-y-2 pt-3 text-sm">
  {!!v.message&&<div role="status" className="text-muted-foreground">{v.message}</div>}
  {v.conflict&&<div className="rounded border p-2"><strong>Latest saved record</strong><p>{v.base?.state.record?.hours_exact??"0"} h · {v.base?.state.record?.bible_studies.length??0} studies</p><p>{v.base?.state.record?.note??""}</p><Button variant="outline" disabled={v.busy} onClick={async()=>{const next=await v.discard();if(next)onApply(next.scope.state);}}>Discard draft and use latest</Button></div>}
  {v.pending.map(p=><Button key={p.id} variant="outline" disabled={readOnly||v.busy||v.conflict} onClick={async()=>{const next=await v.retry(p);if(next)onApply(next);}}>Retry original {p.payload.kind==="visit"?"visit":"record"} save</Button>)}
  <Button disabled={readOnly||v.blocked||!dirty} onClick={onSave} className="w-full">{v.busy?"Saving…":"Save record"}</Button>
  {dirty&&!v.conflict&&!v.pending.length&&<Button variant="ghost" disabled={v.busy} onClick={async()=>{const next=await v.discard();if(next)onApply(next.scope.state);}}>Discard local changes</Button>}
 </div>;
}
