const {chromium}=require("playwright-core");const assert=require("node:assert/strict");const {spawn}=require("node:child_process");const fs=require("node:fs");
const sim=fs.readFileSync("/tmp/cong-field-network-device","utf8").trim();
function native(method,log){
 return new Promise((resolve,reject)=>{
  const output=fs.openSync(log,"w");
  const p=spawn("xcodebuild",["-project","CONG.xcodeproj","-scheme","CONGQA","-destination","platform=iOS Simulator,id="+sim,"-derivedDataPath","/tmp/cong-field-ui-dd","-parallel-testing-enabled","NO","-only-testing:CONGUITests/CONGUITests/"+method,"test","CODE_SIGNING_ALLOWED=YES","CODE_SIGN_IDENTITY=-","ARCHS=arm64","ONLY_ACTIVE_ARCH=YES"],{cwd:"/tmp/cong-field-ui-fixture",stdio:["ignore",output,output]});
  p.on("exit",c=>{fs.closeSync(output);c===0?resolve():reject(Error("Native test failed: "+log));});
 });
}
(async()=>{
 const browser=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true,args:["--no-first-run","--no-default-browser-check","--disable-background-networking"]});
 try{
  const ctx=await browser.newContext({viewport:{width:450,height:900}});
  const page=await ctx.newPage();page.on("pageerror",e=>console.error("PAGE ERROR",e));page.on("dialog",d=>d.accept());
  await page.goto("http://127.0.0.1:59374/ui.html");await page.getByRole("button",{name:"Synthetic login"}).click();
  const hours=page.locator('input[type="number"]').first(),note=page.getByPlaceholder("Credits...?");
  await hours.waitFor({timeout:20000});
  await page.waitForFunction(()=>document.querySelector('input[type="number"]')?.value==="18.25"&&!document.querySelector('input[type="number"]').closest('fieldset').disabled,{timeout:20000});
  console.log("PASS actual OG browser calendar/NumberFlow loaded 18.25 h");
  await note.fill("Browser UI before native");await page.getByRole("button",{name:"Save record",exact:true}).click();
  await page.getByRole("status").filter({hasText:"Saved to CONG."}).waitFor({timeout:15000});
  const base=await page.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));assert.equal(base.state.record.note,"Browser UI before native");
  console.log("PASS actual browser UI saved note via scoped PostgREST RPC");console.log("Starting native simulator actual local PostgREST save...");
  await native("testFieldServiceRealPostgrestNativeSave","/tmp/cong-field-postgrest/native-save.log");
  const afterNative=await page.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));assert.equal(afterNative.state.record.hours_exact,"19.25");assert.equal(afterNative.state.record.note,"Browser UI before native");
  console.log("PASS native UI save visible to actual browser transport; prior browser note retained");
  // The still-open actual browser form holds an earlier revision.
  await note.fill("Browser stale after native");await page.getByRole("button",{name:"Save record",exact:true}).click();
  await page.getByText("Latest saved record",{exact:true}).waitFor({timeout:15000});
  assert.ok((await page.getByText("19.25 h", {exact:false}).count())>0);
  console.log("PASS old open versioned browser form shows real server conflict, no overwrite");
  await page.getByRole("button",{name:"Discard draft and use latest"}).click();
  await page.waitForFunction(()=>document.querySelector('input[type="number"]')?.value==="19.25"&&!document.querySelector('input[type="number"]').closest('fieldset').disabled);
  await note.fill("Browser after native");await page.getByRole("button",{name:"Save record",exact:true}).click();
  await page.getByRole("status").filter({hasText:"Saved to CONG."}).waitFor({timeout:15000});
  // Existing actual OG study field, atomic typed contact+call+day.
  const study=page.getByPlaceholder("Type a name and press Enter");await study.fill("Browser synthetic linked study");await study.press("Enter");
  await page.waitForFunction(async()=>{const r=await qa.readVersionedDay(qa.owner,qa.date());return r.state.record.bible_studies.some(s=>s.startsWith("visit:"));},{timeout:20000});
  const linked=await page.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));assert.equal(linked.state.record.bible_studies.length,1);
  console.log("PASS OG typed study UI created exactly one linked visit via real PostgREST");
  await native("testFieldServiceRealPostgrestBrowserReadback","/tmp/cong-field-postgrest/native-readback.log");
  console.log("PASS native simulator reopens and sees browser latest note via actual PostgREST");
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)});
