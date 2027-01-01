"use client";
import {useEffect,useState} from "react";
import {fieldServicePilotEnabled,knownFieldServicePilot,legacyFieldServiceQueueCount} from "@/lib/db/field-service-contract";
export function useFieldServicePilot(userId:string,active=true){
  const [status,setStatus]=useState<{owner:string;checking:boolean;pilot:boolean;unknown:boolean;owned:number;unbound:number}>({owner:"",checking:true,pilot:false,unknown:false,owned:0,unbound:0});
  useEffect(()=>{
    if(!active)return;
    let cancelled=false;let sequence=0;
    async function check(){
      const attempt=++sequence;
      setStatus(s=>({...s,owner:userId,checking:true}));
      const cached=await knownFieldServicePilot(userId);
      const gate=await fieldServicePilotEnabled(userId);
      const queue=await legacyFieldServiceQueueCount(userId).catch(()=>({owned:0,unbound:0}));
      if(!cancelled&&attempt===sequence)setStatus({owner:userId,checking:false,pilot:gate??cached===true,unknown:gate===null&&(navigator.onLine||cached===null), ...queue});
    }
    void check();
    const onResume=()=>{if(document.visibilityState==="visible")void check();};
    document.addEventListener("visibilitychange",onResume);
    window.addEventListener("online",onResume);
    return()=>{cancelled=true;document.removeEventListener("visibilitychange",onResume);window.removeEventListener("online",onResume);};
  },[userId,active]);
  // Preserve ordinary legacy offline editing when an exact prior nonpilot
  // capability was observed; unknown states are read-only until verified.
  return {...status,blocked:status.owner!==userId||status.checking||status.unknown};
}
