const {chromium}=require("playwright-core");const assert=require("node:assert/strict");const two="22222222-2222-4222-8222-222222222222";
(async()=>{const browser=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true});
try{
 const ctx=await browser.newContext(),p=await ctx.newPage();await p.goto("http://127.0.0.1:59374/?new");await p.waitForFunction(()=>!!window.qa?.legacyOwnedFieldServiceDrafts);
 const login=await p.evaluate(()=>qa.c.auth.signInWithPassword({email:"two@example.invalid",password:"synthetic-password"}));assert.equal(login.data.user.id,two);
 await ctx.setOffline(true);await p.evaluate(async owner=>{await qa.seedFor(owner);localStorage.setItem("field-service-recovery-pause:"+owner,"1");},two);
 await p.evaluate(()=>qa.start());await ctx.setOffline(false);await p.waitForTimeout(3500);
 const ownerBound=await p.evaluate(owner=>qa.legacyOwnedFieldServiceDrafts(owner),two);assert.equal(ownerBound.length,2);
 const markers=await p.evaluate(owner=>qa.legacyFieldServiceMarkers(owner,qa.date()),two);assert.deepEqual(markers,{adds:["Legacy study"],deletes:[]});
 const state=await p.evaluate(owner=>qa.readVersionedDay(owner,qa.date()),two);assert.equal(state.state.writes_enabled,false);assert.equal(state.state.record,null);
 console.log("PASS receipt-safe release before opt-in: local recovery pause retained exact owner-bound old upsert/delete + markers; unselected account server record unchanged");
 const other=await p.evaluate(async()=>{try{await qa.legacyOwnedFieldServiceDrafts(qa.owner);return false}catch{return true}});
 assert.equal(other,true);console.log("PASS recovery inventory refuses another account's scope");
 }finally{await browser.close()}})().catch(e=>{console.error(e);process.exit(1)});
