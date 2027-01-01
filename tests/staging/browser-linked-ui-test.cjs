const {chromium}=require("playwright-core");const assert=require("node:assert/strict");
(async()=>{const b=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true});
try{
 const p=await b.newPage({viewport:{width:450,height:900}});await p.goto("http://127.0.0.1:59374/ui.html");await p.getByRole("button",{name:"Synthetic login"}).click();
 await p.waitForFunction(()=>document.querySelector("input[type=number]")?.value==="19.25"&&!document.querySelector("input[type=number]").closest("fieldset").disabled);
 let first=await p.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));assert.equal(first.state.record.bible_studies.length,1);
 console.log("PASS browser readback: prior actual typed study commit exactly once after browser closed before receipt");
 const study=p.getByPlaceholder("Type a name and press Enter");await study.fill("Second synthetic linked study");await study.press("Enter");
 await p.getByText("Saved to CONG.",{exact:true}).waitFor({timeout:20000});
 let second=await p.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));assert.equal(second.state.record.bible_studies.length,2);
 const newRef=second.state.record.bible_studies.find(x=>!first.state.record.bible_studies.includes(x));
 assert.ok(newRef?.startsWith("visit:"));
 const rows=await p.evaluate(async v=>{const r=await qa.c.from("calls").select("id,householder_id").eq("id",v).single();return r.data;},newRef.slice(6));assert.equal(rows.id,newRef.slice(6));
 const contact=await p.evaluate(async id=>{const r=await qa.c.from("householders").select("id,name,statuses").eq("id",id).single();return r.data},rows.householder_id);
 assert.equal(contact.name,"Second synthetic linked study");assert.ok(contact.statuses.includes("bible_study"));
 console.log("PASS OG linked add UI confirmed exact server receipt and contact/call linked once");
 const chip=p.getByRole("button",{name:"Second synthetic linked study",exact:true});
 await chip.waitFor({timeout:20000});
 await chip.locator("..").getByRole("button",{name:"×",exact:true}).click();
 // Wait for fresh exact server read with bounded polling, not async DOM predicate.
 let latest;for(let i=0;i<40;i++){latest=await p.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));if(!latest.state.record.bible_studies.includes(newRef))break;await p.waitForTimeout(250);}
 assert.equal(latest.state.record.bible_studies.length,1);assert.equal(latest.state.record.hours_exact,"19.25");assert.equal(latest.state.record.note,"Browser after native");
 console.log("PASS OG linked remove UI confirmed atomic delete and scalar preservation");
 }finally{await b.close()}})().catch(e=>{console.error(e);process.exit(1)});
