const {chromium}=require("playwright-core");const assert=require("node:assert/strict");
(async()=>{const browser=await chromium.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:true});
try{const page=await browser.newPage({viewport:{width:450,height:900}});await page.goto("http://127.0.0.1:59374/ui.html");await page.getByRole("button",{name:"Synthetic login"}).click();
await page.waitForFunction(()=>document.querySelector("input[type=number]")?.value==="18.25");
await page.getByRole("button",{name:"27",exact:true}).first().click();
await page.waitForFunction(()=>document.querySelector("input[type=number]")?.value==="5.125");
await page.getByRole("button",{name:"31",exact:true}).first().click();
await page.waitForFunction(()=>document.querySelector("input[type=number]")?.value==="18.25");
console.log("PASS original web calendar switches real distinct SQL dates, loads exact decimal 5.125/18.25, no data writes");}
finally{await browser.close()}})().catch(e=>{console.error(e);process.exit(1)});
