"use client";
import {useEffect,useState,useRef} from "react";
import {legacyDayStatus,refreshReviewedLegacyDay} from "@/lib/offline/legacy-recovery";
type Status="checking"|"historical"|"refresh"|"ready"|"unavailable";
export function useLegacyDayHold(owner:string,day:string,active=true,protectedOwner=false){
 const scope=useRef({owner,day,active});scope.current={owner,day,active};
 const [state,setState]=useState<{owner:string;day:string;status:Status}>({owner:"",day:"",status:"checking"});
 const [error,setError]=useState("");
 useEffect(()=>{
  if(!active)return;
  let cancelled=false;
  setState({owner,day,status:"checking"});setError("");
  async function check(){
   try{const status=await legacyDayStatus(owner,day,protectedOwner);if(!cancelled)setState({owner,day,status});}
   catch{if(!cancelled)setState({owner,day,status:"unavailable"});}
  }
  void check();const changed=()=>void check();
  window.addEventListener("field-service-outbox-changed",changed);
  window.addEventListener("storage",changed);window.addEventListener("online",changed);
  return()=>{cancelled=true;window.removeEventListener("field-service-outbox-changed",changed);window.removeEventListener("storage",changed);window.removeEventListener("online",changed);};
 },[owner,day,active,protectedOwner]);
 const status=state.owner===owner&&state.day===day?state.status:"checking";
 async function refresh(){
  try{setError("");const rec=await refreshReviewedLegacyDay(owner,day);if(scope.current.owner!==owner||scope.current.day!==day||!scope.current.active)return null;setState({owner,day,status:"ready"});return {record:rec};}
  catch(e){if(scope.current.owner===owner&&scope.current.day===day)setError(e instanceof Error?e.message:"Refresh failed.");return null;}
 }
 return {status,blocked:status!=="ready",error,refresh};
}
