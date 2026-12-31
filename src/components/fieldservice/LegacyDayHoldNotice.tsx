"use client";
import {Button} from "@/components/ui/button";
import type {useLegacyDayHold} from "@/lib/hooks/use-legacy-day-hold";
import type {DailyRecord} from "@/lib/db/types";
export function LegacyDayHoldNotice({hold,onRefresh}:{hold:ReturnType<typeof useLegacyDayHold>;onRefresh:(record:DailyRecord|null)=>void}){
 if(hold.status==="ready"||hold.status==="checking")return null;
 return <div className="px-4 py-2 text-sm" role="status">
   {hold.status==="historical"?"This day has an older offline draft. Review it before editing so local values are not accidentally resaved.":hold.status==="refresh"?"Load the latest saved record before editing this reviewed day.":"Could not verify local offline drafts. Storage is unchanged."}
   {hold.status==="refresh"&&<Button variant="outline" size="sm" onClick={async()=>{const result=await hold.refresh();if(result)onRefresh(result.record);}}>Load latest record</Button>}
   {hold.error&&<p>{hold.error}</p>}
 </div>;
}
