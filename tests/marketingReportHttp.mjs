// Actual built Next routes against a synthetic loopback Auth/PostgREST fixture.
import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { once } from "node:events";
const appPort=47462, dbPort=47461;
const env={...process.env,NEXT_PUBLIC_SUPABASE_URL:"http://127.0.0.1:"+dbPort,NEXT_PUBLIC_SUPABASE_ANON_KEY:"d4-isolated-anon-key",SUPABASE_SERVICE_ROLE_KEY:"d4-isolated-service-key",NEXT_TELEMETRY_DISABLED:"1"};
const uuid=n=>"00000000-0000-4000-8000-"+String(n).padStart(12,"0");
const identities=Object.fromEntries(["admin","editor","reader","inactive","english"].map((kind,i)=>[kind,{id:uuid(i+1),role:kind==="inactive"||kind==="english"?"admin":kind,is_active:kind!=="inactive",preferred_locale:kind==="english"?"en":"cs"}]));
const user=p=>({id:p.id,aud:"authenticated",role:"authenticated",email:"synthetic@example.invalid",created_at:"2026-01-01T00:00:00Z",app_metadata:{},user_metadata:{},identities:[]});
const encode=v=>Buffer.from(JSON.stringify(v)).toString("base64url");
const jwt=p=>encode({alg:"HS256",typ:"JWT"})+"."+encode({sub:p.id,role:"authenticated",aud:"authenticated",exp:Math.floor(Date.now()/1000)+3600,iat:Math.floor(Date.now()/1000)})+".c3ludGhldGlj";
const cookie=p=>"sb-127-auth-token=base64-"+encode({access_token:jwt(p),refresh_token:"synthetic-refresh",token_type:"bearer",expires_at:Math.floor(Date.now()/1000)+3600,expires_in:3600,user:user(p)});
function authenticated(req){
  try{const id=JSON.parse(Buffer.from(req.headers.authorization.split(".")[1],"base64url").toString()).sub;return Object.values(identities).find(p=>p.id===id);}catch{return undefined}
}
const at=h=>"2026-12-28T"+String(h).padStart(2,"0")+":00:00Z";
const tab=uuid(101);
const event=(id,h,kind,slug,referrer=null)=>({id:uuid(id),session_id:tab,created_at:at(h),environment:kind==="reader_open"?"reader":"public",event_type:kind,entity_type:"work",entity_slug:slug,referrer});
const events=[event(200,8,"work_detail_view","synthetic-book","https://www.google.cz/private-sentinel?query=secret"),...Array.from({length:501},(_,i)=>event(300+i,9,"work_detail_view","synthetic-book")),event(201,10,"reader_open","synthetic-book"),event(202,11,"work_detail_view","private-draft")];
const orders=[{id:uuid(900),fulfilled_at:at(11),provider:"manual_qr",currency:"CZK",total_amount_cents:1000,proof_order:uuid(900),proof_provider:"manual_qr",proof_currency:"CZK",proof_amount:1000,proof_method:"admin_attestation",fulfillment_order:uuid(900),fulfillment_ok:true},{id:uuid(901),fulfilled_at:at(12),provider:"manual_qr",currency:"CZK",total_amount_cents:1000}];
const tables={page_views:events,profiles:[{id:uuid(1001),created_at:at(8),role:"reader"}],purchase_intents:[{id:uuid(1002),created_at:at(9)}],orders,works:[{id:uuid(1003),slug:"synthetic-book",title:"Synthetic book",title_cs:"Syntetická kniha",title_en:"Synthetic book",status:"published"},{id:uuid(1004),slug:"private-draft",title:"PRIVATE_DRAFT_SENTINEL",status:"draft"}]};
const observed=[];
let mode="normal";
const db=http.createServer((req,res)=>{
  const url=new URL(req.url,"http://127.0.0.1:"+dbPort);
  res.setHeader("Content-Type","application/json");
  const send=(status,body)=>{res.statusCode=status;res.end(req.method==="HEAD"?"":JSON.stringify(body));};
  const identity=authenticated(req);
  if(url.pathname==="/auth/v1/user")return identity?send(200,user(identity)):send(401,{message:"no session"});
  if(!url.pathname.startsWith("/rest/v1/"))return send(404,{message:"fixture path"});
  const table=url.pathname.split("/").at(-1),select=url.searchParams.get("select")??"";
  const service=req.headers.authorization==="Bearer d4-isolated-service-key";
  if(table==="profiles"&&url.searchParams.get("id")?.startsWith("eq.")){
    const row=identity&&url.searchParams.get("id")==="eq."+identity.id?{...identity,email:"synthetic@example.invalid",handle:"synthetic",display_name:"Synthetic administrator",profile_completed_at:at(8)}:null;
    return send(200,row?[row]:[]);
  }
  const reporting=(table==="page_views"||table==="purchase_intents"||table==="works"&&select==="id,slug,title,title_cs,title_en"||table==="profiles"&&select==="id,created_at"||table==="orders"&&select.startsWith("id,fulfilled_at,"));
  if(reporting){
    observed.push({table,select,service,params:Object.fromEntries(url.searchParams),method:req.method});
    if(!service||req.method!=="GET")return send(403,{message:"report fixture requires service GET"});
    if(mode==="fail"&&table==="page_views")return send(400,{message:"PRIVATE_FAILURE_SENTINEL"});
  }
  let rows=reporting?[...tables[table]]:[];
  // Test actual filters and order, not a fixture that returns the same rows regardless of query.
  for(const [field,filter] of url.searchParams){
    if(["status","role","provider"].includes(field)&&filter.startsWith("eq."))rows=rows.filter(r=>r[field]===filter.slice(3));
    if(field==="slug"&&filter.startsWith("in.("))rows=rows.filter(r=>filter.slice(4,-1).split(",").map(x=>x.replace(/^"|"$/g,"")).includes(r.slug));
    if(["created_at","fulfilled_at"].includes(field)&&filter.startsWith("gte."))rows=rows.filter(r=>Date.parse(r[field])>=Date.parse(filter.slice(4)));
    if(["created_at","fulfilled_at"].includes(field)&&filter.startsWith("lt."))rows=rows.filter(r=>Date.parse(r[field])<Date.parse(filter.slice(3)));
  }
  rows.sort((a,b)=>String(a.created_at??a.fulfilled_at??"").localeCompare(String(b.created_at??b.fulfilled_at??""))||a.id.localeCompare(b.id));
  const count=mode==="too_large"&&table==="page_views"?50001:rows.length;
  const offset=Number(url.searchParams.get("offset")??0),limit=Number(url.searchParams.get("limit")??1000);
  rows=rows.slice(offset,offset+limit);
  res.setHeader("Content-Range",rows.length?`${offset}-${offset+rows.length-1}/${count}`:`*/${count}`);
  return send(200,rows);
});
db.listen(dbPort,"127.0.0.1");await once(db,"listening");
const next=spawn(process.execPath,["node_modules/next/dist/bin/next","start","--hostname","127.0.0.1","--port",String(appPort)],{env,stdio:["ignore","pipe","pipe"]});
let logs="";next.stdout.on("data",b=>logs+=b);next.stderr.on("data",b=>logs+=b);
function get(path,profile){
  return new Promise((resolve,reject)=>{
    const req=http.request({hostname:"127.0.0.1",port:appPort,path,headers:{Host:"artales.net",...(profile?{Cookie:cookie(profile)}:{})},timeout:30000},res=>{
      let body="";res.setEncoding("utf8");res.on("data",b=>body+=b);res.on("end",()=>resolve({status:res.statusCode,headers:res.headers,body}));
    });req.on("timeout",()=>req.destroy(new Error("HTTP timeout")));req.on("error",reject);req.end();
  });
}
const base="/member/admin/marketing", query="?from=2026-12-27&to=2026-12-28";
const exp=base+"/export"+query;
try{
  let ready=false;
  for(let i=0;i<80;i++){try{const r=await get(exp);if(r.status===307){ready=true;break}}catch{}await new Promise(r=>setTimeout(r,500))}
  assert.ok(ready,logs);
  for(const p of [undefined,identities.reader,identities.editor,identities.inactive]){
    const before=observed.length;
    const r=await get(exp,p);
    assert.equal(r.status,307,r.body.slice(0,200));
    assert.equal(observed.length,before,"unauthorized report service read");
    assert.doesNotMatch(r.body,/Synthetic book|private-sentinel/);
  }
  const invalid=await get(base+"/export?from=2026-12-27&from=2026-12-28&to=2026-12-28",identities.admin);
  assert.equal(invalid.status,400,invalid.body);
  const r=await get(exp,identities.admin);
  assert.equal(r.status,200,r.body.slice(0,400));assert.match(r.headers["content-type"],/text\/csv/);assert.match(r.headers["cache-control"],/no-store/);
  assert.match(r.headers["content-disposition"],/artales-marketing-2026-12-27-2026-12-28.csv/);
  assert.ok(r.body.includes('"observed_tabs";"";"";"progressedTabs";"1"'));
  assert.ok(r.body.includes('"source";"google";"";"tabs";"1"'));
  assert.ok(r.body.includes('"business";"";"";"confirmations";"1"'));
  assert.ok(r.body.includes('"business";"";"";"profiles";"1"'));
  assert.ok(r.body.includes('"work";"synthetic-book";"Synthetic book";"readerTabs";"1"'));
  assert.doesNotMatch(r.body,/private-sentinel|PRIVATE_DRAFT_SENTINEL|private-draft|query=secret|synthetic@example|00000000-0000/);
  assert.ok(observed.some(o=>o.table==="page_views"&&o.params.offset==="500"),"pagination missing");
  assert.ok(observed.filter(o=>o.table==="works").every(o=>o.params.status==="eq.published"));
  assert.ok(observed.every(o=>o.service&&o.method==="GET"&&!/user_id|user_agent|email|provider_payment_id,/.test(o.select)));
  console.log("PASS actual authenticated aggregate export and pagination; unauthorized routes denied");
  for(const [p,title] of [[identities.admin,"Marketingová analytika"],[identities.english,"Marketing analytics"]]){
    const page=await get(base+query,p);assert.equal(page.status,200,page.body.slice(0,300));
    assert.ok(page.body.includes(title),"missing "+title);
    assert.ok(page.body.includes(p===identities.admin?"Syntetická kniha":"Synthetic book"),"missing localized work");
    assert.doesNotMatch(page.body,/PRIVATE_DRAFT_SENTINEL|private-sentinel/);
  }
  console.log("PASS actual CZ/EN admin page");
  if(process.env.ARTALES_MARKETING_BROWSER==="1"){
    // Reuse the running synthetic Auth/PostgREST fixture; no real user or data.
    const browser=spawn("python",["tests/marketingReportLayout.py"],{env:{...process.env,MARKETING_FIXTURE_URL:"http://127.0.0.1:"+appPort+base,MARKETING_FIXTURE_CS:cookie(identities.admin),MARKETING_FIXTURE_EN:cookie(identities.english)},stdio:"inherit"});
    const [exitCode]=await once(browser,"exit");
    assert.equal(exitCode,0,"Chromium marketing layout regression");
  }
  const invalidPage=await get(base+"?from=2026-12-28&to=2026-12-27",identities.admin);
  assert.equal(invalidPage.status,200);
  assert.match(invalidPage.body,/role="alert"/);
  assert.doesNotMatch(invalidPage.body,/data-marketing-metrics/);
  mode="fail";
  const failedPage=await get(base+query,identities.admin);assert.equal(failedPage.status,200);assert.match(failedPage.body,/role="alert"/);assert.doesNotMatch(failedPage.body,/PRIVATE_FAILURE_SENTINEL|data-marketing-metrics/);
  const failed=await get(exp,identities.admin);assert.equal(failed.status,503,failed.body);assert.doesNotMatch(failed.body,/PRIVATE_FAILURE_SENTINEL|section;|progressedTabs/);
  mode="too_large";
  const large=await get(exp,identities.admin);assert.equal(large.status,422,large.body);
  console.log("PASS unavailable and bounded over-limit export");
}finally{
  next.kill("SIGTERM");db.close();
  if(logs)console.log(logs.slice(-6000));
}
