const {chromium}=require("playwright-core");const assert=require("node:assert/strict");
(async()=>{
 const browser=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true,args:["--no-first-run","--no-default-browser-check","--disable-background-networking"]});
 try{
  const context=await browser.newContext();
  const page=await context.newPage();page.on("pageerror",e=>console.error("PAGE ERROR",e));
  await page.goto("http://127.0.0.1:59374/?old");await page.waitForFunction(()=>!!window.qa);
  const user=await page.evaluate(()=>qa.login());assert.equal(user,"11111111-1111-4111-8111-111111111111");
  await page.evaluate(async()=>{await navigator.serviceWorker.register("/sw.js");});
  await page.waitForFunction(()=>!!navigator.serviceWorker.controller);
  assert.equal(await page.evaluate(()=>typeof qa.legacyFieldServiceMarkers),"undefined");
  console.log("PASS updated service worker controls still-loaded ORIGINAL JS document; no page upgrade yet");
  await context.setOffline(true);
  await page.evaluate(()=>qa.seed());
  let before=await page.evaluate(()=>qa.snapshot());assert.equal(before.queue.length,3);
  console.log("Original loaded document offline: 3 ordered drafts + localStorage study markers staged");
  await page.evaluate(()=>qa.start());
  await context.setOffline(false);
  await page.waitForTimeout(3500);
  let oldAfter=await page.evaluate(()=>qa.snapshot());
  console.log("Original loaded document on reconnect: retained",oldAfter.queue.map(q=>q.type),"marker retained",oldAfter.marker===before.marker);
  assert.equal(oldAfter.queue.length,1);
  assert.equal(oldAfter.queue[0].type,"add_bible_study_with_visit");
  assert.equal(oldAfter.marker,before.marker);
  // Old bootstrap running right now dropped two drafts despite DB denying.
  console.log("CUTOVER BLOCKER REPRODUCED: original app silently drops rejected old upsert/delete; no server mutation");
  await page.goto("http://127.0.0.1:59374/?new");await page.waitForFunction(()=>!!window.qa?.legacyFieldServiceMarkers);
  const afterUpgrade=await page.evaluate(()=>qa.snapshot());
  assert.equal(afterUpgrade.queue.length,1);assert.equal(afterUpgrade.marker,before.marker);
  const marker=await page.evaluate(()=>qa.legacyFieldServiceMarkers(qa.owner,qa.date()));
  assert.equal(marker.adds[0],"visit:88888888-8888-4888-8888-888888888888");
  console.log("Reload/new document: surviving marker and unbound linked operation retained; two removed items unrecoverable");
  // Modern receipt-safe build still refuses unknown-base replay, rather
  // than silently stamping current server revision onto old data.
  await context.setOffline(true);await page.evaluate(()=>qa.seed());
  const modernBefore=await page.evaluate(()=>qa.snapshot());assert.equal(modernBefore.queue.length,4);
  await page.evaluate(()=>qa.start());await context.setOffline(false);
  await page.waitForTimeout(3500);
  const modernAfter=await page.evaluate(()=>qa.snapshot());assert.deepEqual(modernAfter,modernBefore);
  const owned=await page.evaluate(()=>qa.legacyOwnedFieldServiceDrafts(qa.owner,qa.date()));
  assert.equal(owned.length,1);assert.equal(owned[0].type,"upsert_daily");assert.ok(!("revision" in owned[0].payload));
  const exactMarker=await page.evaluate(()=>qa.legacyFieldServiceMarkers(qa.owner,qa.date()));
  assert.deepEqual(exactMarker,marker);
  console.log("PASS upgraded loaded browser retains all unknown-base queued upsert/delete/linked changes and markers on reconnect; owner-bound review exposes exact old payload only");
  await page.reload();await page.waitForFunction(()=>!!window.qa?.legacyFieldServiceMarkers);
  const final=await page.evaluate(()=>qa.snapshot());assert.deepEqual(final,modernAfter);
  console.log("PASS upgraded reload preserves recoverable queue/markers without stamping revision");
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)});
