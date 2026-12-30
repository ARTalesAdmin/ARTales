// Built Next.js runtime, synthetic identities/Auth/PostgREST/Storage on loopback.
// VERCEL=1 here deliberately simulates trusted ingress; no real client IPs or mail.
import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { once } from "node:events";
const dbPort=47471,appPort=47472,origin="http://127.0.0.1:"+appPort;
const env={...process.env,VERCEL:"1",NEXT_PUBLIC_SUPABASE_URL:"http://127.0.0.1:"+dbPort,NEXT_PUBLIC_SUPABASE_ANON_KEY:"a4-isolated-anon-key",SUPABASE_SERVICE_ROLE_KEY:"a4-isolated-service-key",NEXT_TELEMETRY_DISABLED:"1"};
const uuid=n=>"00000000-0000-4000-8000-"+String(n).padStart(12,"0");
const active={id:uuid(1),role:"reader",is_active:true,preferred_locale:"cs"},inactive={...active,id:uuid(2),is_active:false};
const user=p=>({id:p.id,aud:"authenticated",role:"authenticated",email:"synthetic@example.invalid",created_at:"2026-01-01T00:00:00Z",app_metadata:{},user_metadata:{},identities:[]});
const encode=v=>Buffer.from(JSON.stringify(v)).toString("base64url");
const jwt=p=>encode({alg:"HS256",typ:"JWT"})+"."+encode({sub:p.id,role:"authenticated",aud:"authenticated",exp:Math.floor(Date.now()/1000)+3600,iat:Math.floor(Date.now()/1000)})+".c3ludGhldGlj";
const cookie=p=>"sb-127-auth-token=base64-"+encode({access_token:jwt(p),refresh_token:"synthetic-refresh",token_type:"bearer",expires_at:Math.floor(Date.now()/1000)+3600,expires_in:3600,user:user(p)});
function authenticated(req){
  try{const id=JSON.parse(Buffer.from(req.headers.authorization.split(".")[1],"base64url").toString()).sub;return [active,inactive].find(p=>p.id===id);}catch{return undefined}
}
const observed=[];
const cover="works/synthetic/cover.png";
const png=Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRaoAAAAASUVORK5CYII=","base64");
const db=http.createServer(async(req,res)=>{
  const u=new URL(req.url,"http://127.0.0.1:"+dbPort);
  const chunks=[];for await(const chunk of req)chunks.push(chunk);
  const raw=Buffer.concat(chunks).toString();let body;try{body=JSON.parse(raw)}catch{}
  const identity=authenticated(req);
  observed.push({path:u.pathname,method:req.method,params:Object.fromEntries(u.searchParams),role:req.headers.authorization,body});
  const send=(status,value)=>{res.statusCode=status;res.setHeader("Content-Type","application/json");res.end(req.method==="HEAD"||status===204?"":JSON.stringify(value));};
  if(u.pathname==="/auth/v1/user")return identity?send(200,user(identity)):send(401,{code:"bad_jwt",message:"no session"});
  if(u.pathname==="/auth/v1/recover")return send(200,{});
  if(u.pathname==="/auth/v1/token")return send(400,{code:"invalid_credentials",message:"Invalid login credentials"});
  if(u.pathname==="/auth/v1/signup")return send(400,{code:"signup_disabled",message:"Synthetic signup rejected"});
  if(u.pathname.startsWith("/storage/v1/object/")&&u.pathname.endsWith("/"+cover)){
    assert.equal(req.headers.authorization,"Bearer a4-isolated-anon-key");
    res.writeHead(200,{"Content-Type":"image/png","Content-Length":png.length});return res.end(png);
  }
  if(!u.pathname.startsWith("/rest/v1/"))return send(404,{message:"fixture path"});
  const table=u.pathname.split("/").at(-1);
  if(table==="profiles"&&identity&&u.searchParams.get("id")==="eq."+identity.id)return send(200,[{...identity,email:"synthetic@example.invalid",handle:"synthetic",display_name:"Synthetic reader",profile_completed_at:"2026-12-29T10:00:00Z"}]);
  if(table==="page_views"&&req.method==="POST"){
    assert.equal(req.headers.authorization,"Bearer a4-isolated-service-key");
    return send(201,[]);
  }
  if(table==="reader_notes"){
    if(!identity)return send(403,{message:"fixture requires user identity"});
    if(req.method==="POST")return send(201,body);
    if(req.method==="DELETE")return send(204,null);
    return send(200,[]);
  }
  if(table==="works"&&u.searchParams.get("cover_image_path")==="eq."+cover&&u.searchParams.get("status")==="eq.published")return send(200,[{id:uuid(3)}]);
  res.setHeader("Content-Range","*/0");
  return send(200,[]);
});
db.listen(dbPort,"127.0.0.1");await once(db,"listening");
const next=spawn(process.execPath,["node_modules/next/dist/bin/next","start","--hostname","127.0.0.1","--port",String(appPort)],{env,stdio:["ignore","pipe","pipe"]});
let logs="";next.stdout.on("data",b=>logs+=b);next.stderr.on("data",b=>logs+=b);
function request(path,{method="GET",headers={},chunks=[]}={}){
  return new Promise((resolve,reject)=>{
    const req=http.request({hostname:"127.0.0.1",port:appPort,path,method,headers,timeout:30000},res=>{
      const parts=[];res.on("data",b=>parts.push(b));res.on("end",()=>{const bytes=Buffer.concat(parts);resolve({status:res.statusCode,headers:res.headers,bytes,body:bytes.toString("utf8")});});
    });req.on("timeout",()=>req.destroy(new Error("HTTP timeout")));req.on("error",reject);
    for(const chunk of chunks)req.write(chunk);req.end();
  });
}
const ip=n=>"203.0.113."+n;
const ingress=n=>({"x-vercel-forwarded-for":ip(n)});
const analytics="/api/analytics/page-view",notes="/api/reader/notes";
const analyticsHeaders=n=>({...ingress(n),Cookie:"artales_analytics=allowed_v1","Content-Type":"application/json"});
const json=(path,payload,headers)=>request(path,{method:"POST",headers:{"Content-Type":"application/json",...headers},chunks:[JSON.stringify(payload)]});
const counts=path=>observed.filter(x=>x.path===path).length;
function assertStatus(r,status){assert.equal(r.status,status,r.body.slice(0,200));}
async function authActionName(path,n){
  const r=await request(path,{headers:ingress(n)});assertStatus(r,200);
  const match=r.body.match(/name="(\$ACTION_ID_[^"]+)"/);
  assert(match,"No progressively-enhanced server action field on "+path);
  return match[1];
}
async function action(path,name,entries,n){
  const form=new FormData();form.append(name,"");
  for(const [k,v] of entries)form.append(k,v);
  const response=await fetch(origin+path,{method:"POST",headers:{Origin:origin,...ingress(n)},body:form,redirect:"manual"});
  return {status:response.status,headers:Object.fromEntries(response.headers),body:await response.text()};
}
const redirectTo=(r,needle)=>{assert([303,307,308].includes(r.status),r.status+" "+r.body.slice(0,200));assert.match(r.headers.location??"",needle);};
try{
  let ready=false;
  for(let i=0;i<80;i++){try{const r=await request("/api/media/catalogue?path=bad");if(r.status===400){ready=true;break}}catch{}await new Promise(r=>setTimeout(r,500))}
  assert(ready,logs);
  const input={path:"/work/synthetic?not=stored",sessionId:uuid(4),referrer:"https://www.google.cz/private?q=secret"};
  const before=observed.length;
  const optOut=await json(analytics,input,{...ingress(1),Cookie:cookie(active)});
  assertStatus(optOut,200);assert.equal(observed.length,before,"opt-out performed upstream auth or data access");
  const valid=await json(analytics,input,{...analyticsHeaders(1),Cookie:cookie(active)+"; artales_analytics=allowed_v1"});
  assertStatus(valid,200);assert.equal(counts("/rest/v1/page_views"),1);
  const stored=observed.find(x=>x.path==="/rest/v1/page_views").body;
  assert.equal(stored.path,"/work/synthetic");assert.equal(stored.referrer,"https://www.google.cz");assert.equal(stored.user_id,active.id);
  const afterValid=observed.length;
  assertStatus(await request(analytics,{method:"POST",headers:{...analyticsHeaders(1),"Content-Type":"text/plain"},chunks:["{}"]}),415);
  const oversized='{"pad":"'+("x".repeat(9000))+'"}';
  assertStatus(await request(analytics,{method:"POST",headers:{...analyticsHeaders(1),"Content-Length":Buffer.byteLength(oversized)},chunks:[oversized]}),413);
  // Raw chunked transfer, no Content-Length. The route must bound actual bytes.
  assertStatus(await request(analytics,{method:"POST",headers:analyticsHeaders(1),chunks:[oversized.slice(0,4500),oversized.slice(4500)]}),413);
  assertStatus(await request(analytics,{method:"POST",headers:analyticsHeaders(1),chunks:["{bad"]}),400);
  assertStatus(await json(analytics,{path:{fake:"/work/synthetic"},sessionId:uuid(4)},analyticsHeaders(1)),200);
  assert.equal(observed.length,afterValid,"invalid telemetry reached upstream");
  console.log("PASS actual opt-out, valid beacon, header and chunked bounds, malformed JSON, no upstream side effects");

  const burst=await Promise.all(Array.from({length:121},()=>json(analytics,{},analyticsHeaders(9))));
  assert.equal(burst.filter(r=>r.status===200).length,120);
  const limited=burst.find(r=>r.status===429);assert(limited);assert.match(limited.headers["retry-after"],/^\d+$/);assert.match(limited.headers["cache-control"],/no-store/);
  const blocked=await json(analytics,input,analyticsHeaders(9));assertStatus(blocked,429);assert.equal(observed.length,afterValid);
  assertStatus(await json(analytics,input,analyticsHeaders(10)),200);assert.equal(counts("/rest/v1/page_views"),2);
  // Public cached catalogue must not consume this budget or inspect session cookies.
  const beforeCatalogue=counts("/auth/v1/user");
  const pub=await request("/api/media/catalogue?path="+encodeURIComponent(cover),{headers:{...ingress(9),Cookie:cookie(active)}});
  assertStatus(pub,200);assert.match(pub.headers["cache-control"],/public|s-maxage/);assert.equal(pub.headers["content-type"],"image/png");assert.deepEqual(pub.bytes,png);assert.equal(counts("/auth/v1/user"),beforeCatalogue);assert(!pub.headers["set-cookie"]);
  console.log("PASS actual per-source burst and independent source; public cached catalogue unaffected");

  const note={id:uuid(5),slug:"synthetic",body:"My note",progressPercent:31,scrollY:0,color:"blue",user_id:inactive.id,createdAt:"2026-12-29T10:00:00Z",updatedAt:"2026-12-29T10:00:00Z"};
  const userHeaders={...ingress(11),Cookie:cookie(active)};
  const inactiveHeaders={...ingress(12),Cookie:cookie(inactive)};
  assertStatus(await json(notes,note,ingress(11)),401);
  assertStatus(await json(notes,note,inactiveHeaders),403);
  const noNote=counts("/rest/v1/reader_notes");
  assertStatus(await json(notes,{...note,id:"bad"},userHeaders),400);
  assertStatus(await request(notes,{method:"POST",headers:{"Content-Type":"application/json",...userHeaders},chunks:['{"pad":"',"x".repeat(34000),'"}']}),413);
  assertStatus(await request(notes+"?slug=one&slug=two",{headers:userHeaders}),400);
  assertStatus(await request(notes+"?id=bad",{method:"DELETE",headers:userHeaders}),400);
  assert.equal(counts("/rest/v1/reader_notes"),noNote);
  const saved=await json(notes,note,userHeaders);assertStatus(saved,200);
  assert.equal(JSON.parse(saved.body).note.user_id,active.id);
  assert.match(saved.headers["cache-control"],/no-store/);
  assertStatus(await request(notes+"?slug=synthetic",{headers:userHeaders}),200);
  assertStatus(await request(notes+"?id="+uuid(5),{method:"DELETE",headers:userHeaders}),200);
  const noteReads=observed.filter(x=>x.path==="/rest/v1/reader_notes");
  assert(noteReads.every(r=>r.role.startsWith("Bearer ")&&!r.role.includes("a4-isolated-service-key")));
  assert(noteReads.some(r=>r.method==="DELETE"&&r.params.user_id==="eq."+active.id));
  console.log("PASS actual authenticated reader note create/read/delete, ownership, inactive/anonymous and bounded malformed requests");

  const recover="/forgot-password",recoverField=await authActionName(recover,20);
  let calls=counts("/auth/v1/recover");
  const huge="x".repeat(66000);
  assertStatus(await request(recover,{method:"POST",headers:{...ingress(20),"Content-Type":"application/x-www-form-urlencoded","Content-Length":Buffer.byteLength(huge)},chunks:[huge]}),413);
  redirectTo(await action(recover,recoverField,[["email","x".repeat(321)]],20),/error=invalid_input/);
  redirectTo(await action(recover,recoverField,[["email","a@example.invalid"],["email","b@example.invalid"]],20),/error=invalid_input/);
  assert.equal(counts("/auth/v1/recover"),calls);
  for(let i=0;i<8;i++)redirectTo(await action(recover,recoverField,[["email","synthetic"+i+"@example.invalid"]],20),/success=sent/);
  assert.equal(counts("/auth/v1/recover"),calls+8);
  redirectTo(await action(recover,recoverField,[["email","different@example.invalid"]],20),/error=rate_limited/);
  assert.equal(counts("/auth/v1/recover"),calls+8,"rate-rejected recovery reached mail provider");
  redirectTo(await action(recover,recoverField,[["email","synthetic@example.invalid"]],21),/success=sent/);
  assert.equal(counts("/auth/v1/recover"),calls+9);
  const loginField=await authActionName("/login",20);
  calls=counts("/auth/v1/token");
  redirectTo(await action("/login",loginField,[["email","synthetic@example.invalid"],["password","synthetic-pass"]],20),/error=invalid/);
  assert.equal(counts("/auth/v1/token"),calls+1);
  console.log("PASS actual native Server Actions reject oversized/duplicate credentials, cap recovery before mock provider and preserve independent login");
}finally{
  next.kill("SIGTERM");db.close();
  if(logs)console.log(logs.slice(-6000));
}
