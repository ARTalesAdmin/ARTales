// Actual Next HTTP runtime against a loopback-only fake PostgREST catalogue.
import assert from "node:assert/strict";
import http from "node:http";
import { spawn, spawnSync } from "node:child_process";
import { once } from "node:events";
const appPort=47452, dbPort=47451;
const origin="https://artales.net";
const env={...process.env,NEXT_PUBLIC_SUPABASE_URL:"http://127.0.0.1:"+dbPort,NEXT_PUBLIC_SUPABASE_ANON_KEY:"d5-isolated-anon-key",SUPABASE_SERVICE_ROLE_KEY:"d5-isolated-unused-service",VERCEL_ENV:"production",NEXT_TELEMETRY_DISABLED:"1"};
const author={id:"a1",slug:"synthetic-author",name:"Synthetic author",name_cs:"Syntetický autor",name_en:"Synthetic author",bio:"Public biography",bio_cs:"Veřejný životopis",bio_en:"Public biography",author_type:"person",is_public_visible:true,writing_languages:["en"]};
const collection={id:"c1",slug:"synthetic-collection",title:"Synthetic collection",title_cs:"Syntetická kolekce",title_en:"Synthetic collection",description:"Public collection",description_cs:"Veřejná kolekce",description_en:"Public collection",collection_type:"thematic",is_public_visible:true,sort_order:1};
const base={id:"w000000",slug:"synthetic-book",status:"published",title:"Synthetic book",title_cs:"Syntetická kniha",title_en:"Synthetic book",summary:"Public description",summary_en:"Public description",summary_cs:"Veřejný popis </script><script>synthetic-probe</script>",canonical_language:"en",origin_type:"public_domain",source_label:"manual",isbn_status:"none",authors:author,collections:collection,primary_author_id:author.id,collection_id:collection.id,content_blocks:"PRIVATE_SENTINEL"};
const tables={works:[base,{...base,id:"w999999",slug:"hidden-draft",status:"draft",title:"PRIVATE_DRAFT_SENTINEL"}],authors:[author,{...author,id:"a2",slug:"hidden-author",is_public_visible:false}],collections:[collection,{...collection,id:"c2",slug:"hidden-collection",is_public_visible:false}]};
let fail=false;
const observed=[];
let upstreamCalls=0;
const db=http.createServer((req,res)=>{
  upstreamCalls++;
  const url=new URL(req.url,"http://127.0.0.1:"+dbPort), table=url.pathname.split("/").at(-1);
  res.setHeader("Content-Type","application/json");
  if(!url.pathname.startsWith("/rest/v1/")){res.writeHead(401);res.end(JSON.stringify({message:"no session"}));return}
  const select=url.searchParams.get("select")??"";
  observed.push({table,select,role:req.headers.authorization,status:url.searchParams.get("status"),visible:url.searchParams.get("is_public_visible")});
  if(fail&&["works","authors","collections"].includes(table)){res.writeHead(503);res.end(JSON.stringify({message:"synthetic db failure"}));return}
  let rows=(tables[table]??[]).filter(row=>{
    for(const field of ["status","is_public_visible","slug","primary_author_id"]){
      const value=url.searchParams.get(field);
      if(value?.startsWith("eq.")&&String(row[field])!==value.slice(3))return false;
    }
    return true;
  }).sort((a,b)=>a.id.localeCompare(b.id));
  const count=rows.length;
  const offset=Number(url.searchParams.get("offset")??0),limit=Number(url.searchParams.get("limit")??1000);
  rows=rows.slice(offset,offset+limit);
  if(select==="id,slug")rows=rows.map(({id,slug})=>({id,slug}));
  else rows=rows.map(row=>{const safe={...row};delete safe.content_blocks;return safe;});
  res.setHeader("Content-Range",rows.length?`${offset}-${offset+rows.length-1}/${count}`:`*/${count}`);
  res.end(req.method==="HEAD"?"":JSON.stringify(rows));
});
db.listen(dbPort,"127.0.0.1");await once(db,"listening");
const next=spawn(process.execPath,["node_modules/next/dist/bin/next","start","--hostname","127.0.0.1","--port",String(appPort)],{env,stdio:["ignore","pipe","pipe"]});
let logs="";next.stdout.on("data",b=>logs+=b);next.stderr.on("data",b=>logs+=b);
function get(path,host="artales.net",extra={},method="GET",payload){
  return new Promise((resolve,reject)=>{
    const req=http.request({hostname:"127.0.0.1",port:appPort,path,method,headers:{Host:host,"User-Agent":"Googlebot",...extra},timeout:30000},res=>{
      let body="";res.setEncoding("utf8");res.on("data",b=>body+=b);res.on("end",()=>resolve({status:res.statusCode,headers:res.headers,body}));
    });req.on("timeout",()=>req.destroy(new Error("HTTP timeout")));req.on("error",reject);req.end(payload);
  });
}
function xml(body){
  const check=spawnSync("python3",["-c","import sys, xml.etree.ElementTree as ET; ET.fromstring(sys.stdin.read())"],{input:body,encoding:"utf8"});
  assert.equal(check.status,0,check.stderr);
}
function hasCanonical(body,path){assert.ok(body.includes('rel="canonical" href="'+origin+path+'"'),"canonical missing: "+path)}
try{
  let ready=false;
  for(let i=0;i<80;i++){try{const r=await get("/robots.txt");if(r.status===200){ready=true;break}}catch{}await new Promise(r=>setTimeout(r,500))}
  assert.ok(ready,logs);
  const robots=await get("/robots.txt");assert.match(robots.body,/Sitemap: https:\/\/artales.net\/sitemap.xml/);
  assert.match((await get("/robots.txt","preview.example.test")).body,/Disallow: \//);
  assert.equal((await get("/sitemap.xml","preview.example.test")).status,404);
  const index=await get("/sitemap.xml");assert.equal(index.status,200,index.body);xml(index.body);
  assert.match(index.body,/sitemap-works-1.xml/);assert.doesNotMatch(index.body,/sitemap-works-2.xml/);
  const one=await get("/sitemap-works-1.xml");assert.equal(one.status,200,one.body);assert.match(one.headers["content-type"],/application\/xml/);xml(one.body);
  assert.match(one.body,/synthetic-book\?lang=cs/);assert.match(one.body,/synthetic-book\?lang=en/);assert.doesNotMatch(one.body,/hidden|PRIVATE/);
  for(const [section,publicSlug] of [["authors","synthetic-author"],["collections","synthetic-collection"]]){
    const r=await get("/sitemap-"+section+"-1.xml");assert.equal(r.status,200,r.body);xml(r.body);assert.ok(r.body.includes(publicSlug));assert.doesNotMatch(r.body,/hidden|PRIVATE/);
  }
  const pages=await get("/sitemap-pages-1.xml");assert.equal(pages.status,200);xml(pages.body);assert.doesNotMatch(pages.body,/\/reader\/|\/member|\/account|\/checkout/);
  assert.equal((await get("/sitemap-works-2.xml")).status,404);
  assert.ok(observed.filter(x=>x.select==="id,slug").every(x=>x.role==="Bearer d5-isolated-anon-key"&&(x.status==="eq.published"||x.visible==="eq.true")));
  // Real HTML, metadata, explicit language despite opposing cookie and spoof header.
  const cz=await get("/work/synthetic-book?lang=cs","artales.net",{Cookie:"artales_locale=en","x-artales-catalogue-locale":"en"});
  assert.equal(cz.status,200,cz.body.slice(0,200));assert.match(cz.body,/<html lang="cs"/);assert.match(cz.body,/<title>Syntetická kniha/);
  hasCanonical(cz.body,"/work/synthetic-book?lang=cs");assert.match(cz.body,/hreflang="en"/i);assert.match(cz.body,/application\/ld\+json/);assert.match(cz.body,/"@type":"Book"/);
  assert.doesNotMatch(cz.body,/PRIVATE_SENTINEL|<script>synthetic-probe/);
  const en=await get("/work/synthetic-book?lang=en","artales.net",{Cookie:"artales_locale=cs"});assert.equal(en.status,200);assert.match(en.body,/<html lang="en"/);assert.match(en.body,/<title>Synthetic book/);hasCanonical(en.body,"/work/synthetic-book?lang=en");
  assert.match(en.body,/name="robots" content="index, follow"/);
  for(const [path,type,title] of [["/author/synthetic-author?lang=cs","Person","Syntetický autor"],["/collections/synthetic-collection?lang=cs","CollectionPage","Syntetická kolekce"]]){
    const r=await get(path);assert.equal(r.status,200,r.body.slice(0,400));hasCanonical(r.body,path);assert.ok(r.body.includes('"@type":"'+type+'"'));assert.ok(r.body.includes("<title>"+title));
  }
  const missing=await get("/work/hidden-draft?lang=en");assert.equal(missing.status,404,missing.body.slice(0,400));assert.doesNotMatch(missing.body,/PRIVATE_DRAFT_SENTINEL/);
  const hidden=await get("/author/hidden-author?lang=en");assert.equal(hidden.status,404);
  const draftCollection=await get("/collections/hidden-collection?lang=en");assert.equal(draftCollection.status,404);
  const preview=await get("/gallery?lang=cs","preview.example.test");assert.equal(preview.status,200);assert.match(preview.headers["x-robots-tag"],/noindex/);assert.match(preview.body,/name="robots" content="noindex, nofollow"/);
  const account=await get("/account");assert.match(account.headers["x-robots-tag"],/noindex/);
  const login=await get("/login");assert.match(login.headers["x-robots-tag"],/noindex/);
  assert.ok(observed.every(x=>!x.select.includes("content_blocks") && x.role!=="Bearer d5-isolated-unused-service"));
  // A4 + D5 integration: early returns remain session-independent, bounded and noindex.
  const beforeAdmission=upstreamCalls;
  const analytics="/api/analytics/page-view", notes="/api/reader/notes";
  const consent={Cookie:"artales_analytics=allowed_v1","Content-Type":"application/json"};
  const oversized=" ".repeat(8193);
  const probes=[
    [await get(analytics,"artales.net",{"Content-Type":"text/plain"},"POST","invalid"),200,"ok",true],
    [await get(analytics,"artales.net",{...consent,"Content-Type":"text/plain"},"POST","invalid"),415,"error","json_required"],
    [await get(analytics,"artales.net",{...consent,"Content-Length":Buffer.byteLength(oversized)},"POST",oversized),413,"error","body_too_large"],
    [await get(analytics,"artales.net",consent,"POST","{bad"),400,"error","invalid_json"],
    [await get(notes,"artales.net",{"Content-Type":"text/plain"},"POST","invalid"),415,"error","json_required"],
    [await get(analytics,"preview.example.test",{"Content-Type":"text/plain"},"POST","invalid"),200,"ok",true],
  ];
  for(const [response,status,key,value] of probes){
    assert.equal(response.status,status,response.body);
    assert.equal(JSON.parse(response.body)[key],value);
    assert.match(response.headers["cache-control"],/no-store/);
    assert.match(response.headers["x-robots-tag"],/noindex, nofollow/);
  }
  assert.equal(upstreamCalls,beforeAdmission,"early rejection/opt-out reached upstream");
  console.log("PASS: A4 early admission and noindex coexist without upstream calls");
  // New publication appears at runtime with no rebuild/redeploy, including beyond a shard boundary.
  tables.works.push(...Array.from({length:2000},(_,i)=>({...base,id:"wk"+String(i).padStart(6,"0"),slug:"new-book-"+String(i).padStart(4,"0")})));
  const grown=await get("/sitemap.xml");assert.equal(grown.status,200);xml(grown.body);assert.match(grown.body,/sitemap-works-2.xml/);
  const first=await get("/sitemap-works-1.xml"),second=await get("/sitemap-works-2.xml");assert.equal(first.status,200);assert.equal(second.status,200);xml(first.body);xml(second.body);
  const urls=[...first.body.matchAll(/<loc>(.*?)<\/loc>/g),...second.body.matchAll(/<loc>(.*?)<\/loc>/g)].map(m=>m[1]);assert.equal(urls.length,4002);assert.equal(new Set(urls).size,4002);
  assert.ok(urls.includes(origin+"/work/new-book-1999?lang=cs"));
  tables.works[0].status="archived";
  const updated=await get("/sitemap.xml");assert.doesNotMatch(updated.body,/sitemap-works-2.xml/);assert.doesNotMatch((await get("/sitemap-works-1.xml")).body,/synthetic-book/);
  fail=true;assert.equal((await get("/sitemap.xml")).status,503);assert.equal((await get("/sitemap-works-1.xml")).status,503);
  console.log("PASS: live Next HTTP, root sitemap index/shards, instant publication/unpublication, 2001 entities, visibility and anon scope, XML parsing, CS/EN HTML/canonical, JSON-LD, preview/private/noindex and failure handling");
}catch(e){console.error(logs);throw e}finally{next.kill();db.close();}
