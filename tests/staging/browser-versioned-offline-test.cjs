const {chromium}=require("playwright-core");const assert=require("node:assert/strict");
(async()=>{const browser=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true});
try{
 const ctx=await browser.newContext({viewport:{width:450,height:900}});let p=await ctx.newPage();
 await p.goto("http://127.0.0.1:59374/ui.html");await p.getByRole("button",{name:"Synthetic login"}).click();
 await p.locator("input[type=number]").waitFor({timeout:12000});
 await p.getByRole("button",{name:"28",exact:true}).first().click();
 await p.waitForFunction(()=>document.querySelector("input[type=number]")?.value==="0"&&!document.querySelector("input[type=number]").closest("fieldset").disabled);
 await ctx.setOffline(true);
 await p.locator("input[type=number]").fill("2.25");await p.getByPlaceholder("Credits...?").fill("Browser durable offline");
 await p.getByRole("button",{name:"Save record",exact:true}).click();
 await p.getByText("Save not confirmed. Original request retained for exact retry.",{exact:true}).waitFor({timeout:15000});
 const queued=await p.evaluate(async()=>{const db=await new Promise((resolve,reject)=>{const req=indexedDB.open("mr-app");req.onsuccess=()=>resolve(req.result);req.onerror=()=>reject(req.error)});return await new Promise((resolve,reject)=>{const req=db.transaction("outbox","readonly").objectStore("outbox").getAll();req.onsuccess=()=>resolve(req.result);req.onerror=()=>reject(req.error)})});
 const original=queued.find(q=>q.type==="field_service_versioned");assert.ok(original);assert.equal(original.payload.revision,"0");assert.equal(original.payload.hours,"2.25");
 await p.close();await ctx.setOffline(false);
 p=await ctx.newPage();await p.goto("http://127.0.0.1:59374/ui.html");await p.getByRole("button",{name:"Synthetic login"}).click();await p.locator("input[type=number]").waitFor();
 await p.getByRole("button",{name:"28",exact:true}).first().click();
 await p.getByRole("button",{name:"Retry original record save"}).waitFor({timeout:15000});await p.getByRole("button",{name:"Retry original record save"}).click();
 await p.getByText("Saved to CONG.",{exact:true}).waitFor({timeout:20000});
 const state=await p.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date(-3)));
 assert.equal(state.state.record.hours_exact,"2.25");assert.equal(state.state.record.note,"Browser durable offline");assert.equal(state.state.revision,"1");
 console.log("PASS real versioned OG browser offline save stages exact original revision/request; close/reopen preserves queue; explicit retry saved exact decimal/note to actual PostgREST");
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)});
