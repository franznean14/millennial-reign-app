const {chromium}=require("playwright-core");const assert=require("node:assert/strict");const {spawn}=require("node:child_process");const fs=require("node:fs");
(async()=>{const b=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true});
try{
 const p=await b.newPage({viewport:{width:450,height:900}});await p.goto("http://127.0.0.1:59374/ui.html");await p.getByRole("button",{name:"Synthetic login"}).click();
 await p.waitForFunction(()=>document.querySelector("input[type=number]")?.value==="19.25"&&!document.querySelector("input[type=number]").closest("fieldset").disabled);
 const out=fs.openSync("/tmp/cong-field-postgrest/native-reverse.log","w");
 const child=spawn("xcodebuild",["-project","CONG.xcodeproj","-scheme","CONGQA","-destination","platform=iOS Simulator,id="+fs.readFileSync("/tmp/cong-field-network-device","utf8").trim(),"-derivedDataPath","/tmp/cong-field-ui-dd","-parallel-testing-enabled","NO","-only-testing:CONGUITests/CONGUITests/testFieldServiceNativeStaleAfterBrowserSave","test","CODE_SIGNING_ALLOWED=YES","CODE_SIGN_IDENTITY=-","ARCHS=arm64","ONLY_ACTIVE_ARCH=YES"],{cwd:"/tmp/cong-field-ui-fixture",stdio:["ignore",out,out]});
 const result=new Promise((res,rej)=>child.on("exit",c=>{fs.closeSync(out);c===0?res():rej(Error("Native reverse UI test failed"));}));
 result.catch(()=>{});
 for(let i=0;i<400;i++){if(fs.readFileSync("/tmp/cong-field-postgrest/bridge.log","utf8").includes("native_stale_ready=reverse-20261231"))break;if(child.exitCode!==null)throw Error("Native test stopped before browser handshake");await p.waitForTimeout(250);}
 assert.ok(fs.readFileSync("/tmp/cong-field-postgrest/bridge.log","utf8").includes("native_stale_ready=reverse-20261231"));
 await p.getByPlaceholder("Credits...?").fill("Browser writes first");await p.getByRole("button",{name:"Save record",exact:true}).click();
 await p.getByText("Saved to CONG.",{exact:true}).waitFor({timeout:12000});
 console.log("PASS browser saved while native UI held prior revision");
 await result;
 const latest=await p.evaluate(()=>qa.readVersionedDay(qa.owner,qa.date()));assert.equal(latest.state.record.hours_exact,"20.25");assert.equal(latest.state.record.note,"Browser writes first");
 console.log("PASS actual native UI rejected stale save, explicitly reviewed latest and saved fresh edit; browser note preserved");
 }finally{await b.close()}})().catch(e=>{console.error(e);process.exit(1)});
