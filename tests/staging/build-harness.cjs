const esbuild=require("esbuild"),path=require("path");
const roots={old:path.resolve("old-src/src"),new:"/tmp/cong-live-write-contract/src"};
async function build(kind,entry,out=kind+".js"){
 const root=roots[kind];
 await esbuild.build({entryPoints:[entry],bundle:true,outfile:out,platform:"browser",format:"iife",target:"es2020",jsx:"automatic",nodePaths:["/Users/yor/Documents/millennial/cong/node_modules"],define:{"process.env.NEXT_PUBLIC_SUPABASE_URL":JSON.stringify("http://127.0.0.1:59374"),"process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY":JSON.stringify("synthetic-anon-key"),"process.env.NEXT_PUBLIC_CONG_VERSIONED_FIELD_SERVICE":"\"0\"","process.env.NODE_ENV":"\"production\""},plugins:[{name:"app-alias",setup(build){build.onResolve({filter:/^@\//},async(args)=>build.resolve(path.join(root,args.path.slice(2)),{kind:args.kind,resolveDir:root}));}}]});
}
Promise.all([build("old","harness-entry.ts"),build("new","new-entry.ts"),build("new","ui-entry.tsx","ui.js")]).catch(e=>{console.error(e);process.exit(1)});
