/* eslint-disable @typescript-eslint/no-require-imports */
// Optional browser fixture: NODE_PATH pointing at esbuild and playwright-core.
// Use CHROME_PATH for installed Chrome; otherwise use a Playwright Chromium install.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const esbuild = require("esbuild");
const { chromium } = require("playwright-core");
const postcss = require("postcss");
const tailwind = require("@tailwindcss/postcss");
const repo = path.resolve(__dirname, "..");
const fixture = `
import { createRoot } from "react-dom/client";
import { CongregationSetup } from "./src/components/congregation/CongregationSetup";
import { MinistryLandingSection } from "./src/components/sections/MinistryLandingSection";
const p = new URLSearchParams(location.search);
const viewer = p.get("viewer");
const destination = (name) => document.querySelector("output").textContent = name;
if (p.has("dark")) document.documentElement.classList.add("dark");
createRoot(document.getElementById("app")).render(viewer === "ministry"
  ? <div className="flex min-h-screen flex-col px-4"><MinistryLandingSection congregation="Sample congregation" canOpenBusiness={!p.has("noBwi")}
      onHouseToHouse={() => destination("House-to-house contacts")} onBusiness={() => destination("BWI establishments")} /></div>
  : <div className="p-4"><CongregationSetup admin={viewer === "admin"} assigned={viewer === "admin" || viewer === "additional"} /></div>);
`;
const fakeSupabase = `
const p = new URLSearchParams(location.search);
const id = "01234567-89ab-cdef-0123-456789abcdef";
window.fixtureCalls = [];
let grant = null;
let additionalAccepted = false;
export function createSupabaseBrowserClient() { return { rpc: async (name, args) => {
  window.fixtureCalls.push({name,args});
  switch (name) {
    case "list_my_additional_congregation_setup_grants":
      return {data:p.get("viewer")==="additional"&&!additionalAccepted?[{id,congregation_name:"Second congregation",congregation_address:"Second meeting place",expires_at:"2027-01-02T00:00:00Z"}]:[],error:null};
    case "list_my_additional_congregations":
      return {data:additionalAccepted?[{id,congregation_name:"Second congregation",congregation_address:"Second meeting place"}]:[],error:null};
    case "accept_additional_congregation_setup_grant":
      additionalAccepted=true; return {data:id,error:null};
    case "issue_additional_congregation_setup_grant":
      grant = {id, congregation_name:args.unit_name, recipient_email:args.recipient_email, expires_at:"2027-01-02T00:00:00Z"}; return {data:id,error:null};
    case "list_pending_congregation_setup_grants":
      return {data: grant ? [grant] : [], error:null};
    case "issue_congregation_setup_grant":
      grant = {id, congregation_name:args.unit_name, recipient_email:args.recipient_email, expires_at:"2027-01-02T00:00:00Z"};
      return {data:id,error:null};
    case "revoke_congregation_setup_grant":
      grant = null; return {data:true,error:null};
    case "list_my_congregation_setup_grants":
      return {data:p.get("viewer")==="recipient" ? [{id,congregation_name:"Sample congregation",congregation_address:"Sample meeting place",expires_at:"2027-01-02T00:00:00Z"}] : [],error:null};
    case "accept_congregation_setup_grant":
      return {data:null,error:{message:"congregation_setup_unavailable"}};
    default: throw new Error("Unexpected RPC: " + name);
  }
} } }
`;

(async () => {
  const bundle = await esbuild.build({
    stdin: {contents:fixture, sourcefile:"cong-workspace-fixture.tsx",resolveDir:repo,loader:"tsx"},
    absWorkingDir:repo, tsconfig:path.join(repo,"tsconfig.json"), jsx:"automatic", bundle:true,write:false,
    define:{"process.env.NODE_ENV":"\"production\""},
    plugins:[{name:"synthetic-supabase",setup(build){
      build.onResolve({filter:/^@\/lib\/supabase\/client$/}, () => ({path:"fake-supabase",namespace:"fixture"}));
      build.onLoad({filter:/.*/,namespace:"fixture"},() => ({contents:fakeSupabase,loader:"js"}));
    }}],
  });
  const cssFile = path.join(repo,"src/app/globals.css");
  const { css } = await postcss([tailwind({base:repo,optimize:false})]).process(fs.readFileSync(cssFile,"utf8"),{from:cssFile});
  const server = http.createServer((req,res) => {
    if (req.url === "/fixture.js") {
      res.setHeader("Content-Type","application/javascript"); res.end(bundle.outputFiles[0].text); return;
    }
    res.setHeader("Content-Type","text/html; charset=utf-8");
    res.end(`<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><style>${css}</style><div id="app"></div><output></output><script src="/fixture.js"></script>`);
  });
  await new Promise(resolve => server.listen(0,"127.0.0.1",resolve));
  try {
    const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || undefined, headless:true });
    try {
      const url = "http://127.0.0.1:"+server.address().port;
      for (const viewport of [{width:390,height:844},{width:1350,height:930}]) {
        const page=await browser.newPage({viewport});
        page.setDefaultTimeout(7000);
        const errors=[];
        page.on("pageerror",e=>errors.push(e.message));
        await page.goto(url+"/?viewer=ministry&dark");
        await page.getByRole("heading",{name:"Ministry"}).waitFor();
        await page.getByRole("button",{name:/House-to-house/}).click();
        assert.equal(await page.locator("output").textContent(),"House-to-house contacts");
        await page.getByRole("button",{name:/Business witnessing/}).click();
        assert.equal(await page.locator("output").textContent(),"BWI establishments");
        assert(await page.evaluate(()=>document.documentElement.scrollWidth <= innerWidth));
        await page.goto(url+"/?viewer=ministry&noBwi");
        await page.getByRole("heading",{name:"Ministry"}).waitFor();
        assert.equal(await page.getByRole("button",{name:/Business witnessing/}).count(),0);

        await page.goto(url+"/?viewer=admin");
        await page.getByRole("button",{name:"Congregation setup permissions"}).click();
        const dlg=page.getByRole("dialog");
        await dlg.getByLabel("Account email").fill("publisher@example.test");
        await dlg.getByLabel("Verification reference").fill("Synthetic office confirmation");
        await dlg.getByLabel("Name",{exact:true}).fill("Sample congregation");
        await dlg.getByLabel("Address",{exact:true}).fill("Sample meeting place");
        await dlg.getByRole("button",{name:"Issue setup permission"}).click();
        await dlg.getByText(/Permission issued/).waitFor();
        await dlg.getByRole("button",{name:"Revoke",exact:true}).click();
        await dlg.getByText("Permission revoked.",{exact:true}).waitFor();
        assert.equal(await dlg.getByRole("button",{name:"Revoke",exact:true}).count(),0);

        await dlg.getByLabel("Permission type").selectOption("additional");
        await dlg.getByLabel("Account email").fill("publisher@example.test");
        await dlg.getByLabel("Verification reference").fill("Synthetic confirmed second unit");
        await dlg.getByLabel("Name",{exact:true}).fill("Second congregation");
        await dlg.getByLabel("Address",{exact:true}).fill("Second meeting place");
        await dlg.getByRole("button",{name:"Issue setup permission"}).click();
        await dlg.getByText(/Permission issued/).waitFor();
        assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(c=>c.name==="issue_additional_congregation_setup_grant").length),1);
        await dlg.getByRole("button",{name:"Revoke",exact:true}).click();
        await dlg.getByText("Permission revoked.",{exact:true}).waitFor();
        await page.goto(url+"/?viewer=recipient");
        await page.getByRole("heading",{name:"Finish congregation setup"}).waitFor();
        await page.getByRole("button",{name:"Create congregation"}).click();
        await page.getByRole("status").getByText("This setup permission is no longer available.").waitFor();
        assert.deepEqual(await page.evaluate(()=>window.fixtureCalls.at(-1)),{
          name:"accept_congregation_setup_grant",args:{grant_id:"01234567-89ab-cdef-0123-456789abcdef"}
        });
        await page.goto(url+"/?viewer=additional");
        await page.getByRole("heading",{name:"Create another congregation"}).waitFor();
        await page.getByRole("button",{name:"Review creation"}).click();
        await page.getByRole("dialog").getByRole("button",{name:"Confirm creation"}).click();
        await page.getByRole("heading",{name:"Additional congregations"}).waitFor();
        assert.equal(await page.getByText("New congregation created; your current membership stays unchanged.",{exact:true}).count(),1);
        assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(c=>c.name==="accept_additional_congregation_setup_grant").length),1);
        assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(c=>c.name==="accept_congregation_setup_grant").length),0);
        await page.goto(url+"/?viewer=uninvited");
        await page.waitForFunction(()=>window.fixtureCalls?.length===1);
        assert.equal(await page.getByRole("button",{name:/create congregation|setup permissions/i}).count(),0);
        assert.deepEqual(errors,[]);
        await page.close();
        console.log(viewport.width + "px: ministry, first/additional permit issuance and redemption UI, revocation and uninvited view pass");
      }
    } finally { await browser.close(); }
  } finally {server.close();}
})().catch(error=>{ console.error(error); process.exitCode=1; });
