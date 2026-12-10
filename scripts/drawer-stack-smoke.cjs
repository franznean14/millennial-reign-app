/* eslint-disable @typescript-eslint/no-require-imports -- optional tools may come from NODE_PATH */
// Optional real-browser coverage for the shared modal primitives.
// Make esbuild and playwright-core available (in node_modules or NODE_PATH),
// then run: node scripts/drawer-stack-smoke.cjs
// Requires the Playwright WebKit browser. Use --baseline to replay origin/main.
const assert = require("node:assert/strict");
const {execFileSync} = require("node:child_process");
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const {createRequire} = require("node:module");
const repo = fs.realpathSync(path.join(__dirname, ".."));
const rq = createRequire(path.join(repo,"package.json"));
const esbuild = require("esbuild");
const {webkit, devices} = require("playwright-core");
const baseline = process.argv.includes("--baseline");
const fixture = `
import React, {useState} from "react";
import {createRoot} from "react-dom/client";
import {
  Drawer, DrawerContent, DrawerWideLeftContent, DrawerWideRightContent,
  DrawerTitle, DrawerDescription, DrawerClose,
} from "./src/components/ui/drawer";
import {
  Dialog, DialogContent, DialogTitle, DialogDescription,
} from "./src/components/ui/dialog";
const phone=innerWidth<768;
function Fixture() {
  const [open,setOpen] = useState({});
  const [activated,setActivated] = useState(0);
  const change=(id, next) => setOpen(s=>({...s,[id]:next}));
  const button=(id)=> <button type="button" onClick={()=>change(id,true)}>Open {id}</button>;
  function panel(id, options, children) {
    const {tier, height=40, left=false, nested=false} = options;
    const Pane=phone?DrawerContent:left?DrawerWideLeftContent:DrawerWideRightContent;
    return <Drawer open={!!open[id]} onOpenChange={next=>change(id,next)}
      direction={phone?"bottom":left?"left":"right"} nested={nested} autoFocus>
      <Pane data-test-panel={id} style={{height:phone?height+"vh":undefined,background:"#fff"}}
        stackAboveStackedParentSheet={phone && tier === 2} stackAboveParentSheet={phone && tier === 1}>
        <DrawerTitle>{id}</DrawerTitle><DrawerDescription>Fixture {id}</DrawerDescription>
        <button type="button" data-primary={id} onClick={()=>setActivated(x=>x+1)}>Touch {id}</button>
        {children}
        <DrawerClose>Close {id}</DrawerClose>
      </Pane>
    </Drawer>;
  }
  return <main>
    {button("parent")}
    <output id="activated">{activated}</output>
    {/* Child intentionally precedes parent in React declaration order. */}
    {panel("child",{height:55,left:true},<>{button("leaf")}{panel("leaf",{height:40,nested:true},button("dialog"))}</>)}
    <Dialog open={!!open.dialog} onOpenChange={v=>change("dialog",v)}>
      <DialogContent data-test-panel="dialog" style={{background:"#fff"}}>
        <DialogTitle>dialog</DialogTitle><DialogDescription>Fixture dialog</DialogDescription>
        {button("tail")}
      </DialogContent>
    </Dialog>
    {panel("parent",{tier:2,height:85},button("child"))}
    {panel("tail",{height:30,left:true},<p>Depth five</p>)}
  </main>;
}
createRoot(document.getElementById("app")).render(<Fixture/>);
`;
function read(p) {
  return baseline
    ? execFileSync("git",["show","origin/main:"+p],{cwd:repo,encoding:"utf8"})
    : fs.readFileSync(path.join(repo,p),"utf8");
}
(async()=>{
  const plugin={name:"baseline",setup(build){if(!baseline)return;
    build.onLoad({filter:/src\/(components\/ui\/(drawer|dialog)\.tsx|lib\/theme\/drawer-stack-z-index\.ts)$/},args=>({
      contents:read(path.relative(repo,args.path)),loader:args.path.endsWith(".tsx")?"tsx":"ts",resolveDir:path.dirname(args.path)
    }));
  }};
  const bund=await esbuild.build({stdin:{contents:fixture,sourcefile:"drawer-stack-fixture.tsx",resolveDir:repo,loader:"tsx"},
    absWorkingDir:repo,tsconfig:path.join(repo,"tsconfig.json"),bundle:true,write:false,
    define:{"process.env.NODE_ENV":"\"production\""},plugins:[plugin],logLevel:"error"});
  const appCss=read("src/app/globals.css");
  const postcss=rq("postcss");
  const tailwind=rq("@tailwindcss/postcss");
  const {css}=await postcss([tailwind({base:repo,optimize:false})]).process(appCss,{from:path.join(repo,"src/app/globals.css")});
  const html=`<!doctype html><html><head><meta name=viewport content="width=device-width,initial-scale=1"><style>${css}</style></head><body><div id=app></div><script src="/fixture.js"></script></body></html>`;
  const server=http.createServer((req,res)=>{
    if(req.url==="/fixture.js"){res.setHeader("Content-Type","application/javascript");res.end(bund.outputFiles[0].text);}
    else {res.setHeader("Content-Type","text/html");res.end(html);}
  });
  await new Promise(resolve=>server.listen(0,"127.0.0.1",resolve));
  try {
    const browser = await webkit.launch();
    try {
      for(const [label,options] of [["phone",{...devices["iPhone 15"]}],["tablet",{...devices["iPad Pro 11 Landscape"]}]]){
        const opts = {...options};
        delete opts.defaultBrowserType;
        const page=await browser.newPage(opts);
        page.setDefaultTimeout(3200);
        await page.goto("http://127.0.0.1:"+server.address().port);
        const panel=id=>page.locator(`[data-test-panel="${id}"]`);
        const show=async (id,from)=> {
          const scope=from?panel(from):page;
          await scope.getByRole("button",{name:"Open "+id,exact:true}).click();
          await panel(id).waitFor({state:"visible"});
          await page.waitForFunction(id=>{
            const element=document.querySelector('[data-test-panel="'+id+'"]');
            const rect=element.getBoundingClientRect();
            const hit=document.elementFromPoint(rect.x+rect.width/2,rect.y+rect.height/2);
            return !!hit && element.contains(hit);
          },id,{timeout:1800}).catch(async e=>{
            const evidence=await page.evaluate(id=>{
              const element=document.querySelector('[data-test-panel="'+id+'"]');
              const rect=element.getBoundingClientRect();
              const hit=document.elementFromPoint(rect.x+rect.width/2,rect.y+rect.height/2);
              return {expected:id,actual:hit?.closest('[data-test-panel]')?.getAttribute('data-test-panel'),panels:[...document.querySelectorAll('[data-test-panel]')].map(n=>({id:n.getAttribute('data-test-panel'),z:getComputedStyle(n).zIndex}))};
            },id);
            throw new Error(label+" wrong panel ordering "+JSON.stringify(evidence),{cause:e});
          });
        };
        await show("parent");
        await show("child","parent");
        const info=await page.evaluate((isPhone)=>{
          const parent=document.querySelector('[data-test-panel="parent"]');
          const child=document.querySelector('[data-test-panel="child"]');
          const p=parent.getBoundingClientRect(), c=child.getBoundingClientRect();
          const xy=isPhone?[innerWidth/2,(p.y+c.y)/2]:[innerWidth-20,innerHeight/2];
          const hit=document.elementFromPoint(...xy);
          return {xy,isBackdrop:hit?.hasAttribute("data-vaul-overlay"),parentInaccessible:parent.getAttribute("aria-hidden")==="true"};
        },label==="phone");
        assert.ok(info.isBackdrop,label+" latest backdrop must cover remaining parent panel");
        assert.ok(info.parentInaccessible,label+" parent is hidden to AT while child active");
        if(label==="phone") await page.touchscreen.tap(...info.xy); else await page.mouse.click(...info.xy);
        await panel("child").waitFor({state:"hidden"});
        await panel("parent").locator('[data-primary="parent"]').click();
        assert.equal(await page.locator("#activated").textContent(),"1");
        await show("child","parent");
        await show("leaf","child");
        await show("dialog","leaf");
        await show("tail","dialog");
        for(const id of ["tail","dialog","leaf","child"]){
          await page.keyboard.press("Escape");
          await panel(id).waitFor({state:"hidden"});
          await panel("parent").waitFor({state:"visible"});
        }
        await panel("parent").locator('[data-primary="parent"]').click();
        assert.equal(await page.locator("#activated").textContent(),"2");
        await show("child","parent");
        await panel("child").getByRole("button",{name:"Close child",exact:true}).click();
        await panel("child").waitFor({state:"hidden"});
        await panel("parent").getByRole("button",{name:"Close parent",exact:true}).click();
        await panel("parent").waitFor({state:"hidden"});
        console.log("PASS",label,browser.browserType().name(),": chronological layering; backdrop pointer; modal isolation; five levels; top-only Escape; parent re-enabled; reopen and close");
        await page.close();
      }
    }finally{await browser.close();}
  }finally{server.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
