import test from "node:test";
import assert from "node:assert/strict";
import { abuseResponse, admissionAccount, admissionRejection, admissionRules, admissionSource, declaredLengthGuard, entryHeaderRejection, entryPolicy, jsonHeaderGuard, JSON_LIMITS, LocalAdmission } from "../lib/abuseGuard";
import { readBoundedJson } from "../lib/boundedJson";
import { parseAnalyticsInput } from "../lib/analyticsInput";
import { parseNoteInput, validNoteId, validNoteSlug } from "../lib/readerNoteInput";
import { readAuthField, safeAuthNext, authFailure } from "../lib/authAbuse";

const uuid="00000000-0000-4000-8000-000000000001";
const header=(ip:string)=>new Headers({"x-vercel-forwarded-for":ip});
test("local fixed-window atomic budget, reset, independent source and route, exact retry",async()=>{
  let now=42;
  const state=new LocalAdmission(()=>now), rule="recoveryMail";
  const a=admissionSource(header("203.0.113.1"),true)!,b=admissionSource(header("203.0.113.2"),true)!;
  // Promise concurrency cannot race the synchronous admission check.
  const allowed=await Promise.all(Array.from({length:20},async()=>state.take(rule,a)));
  assert.equal(allowed.filter(r=>r.allowed).length,admissionRules[rule].source);
  assert.deepEqual(state.take(rule,a),{allowed:false,retryAfter:60});
  assert.equal(state.take(rule,b).allowed,true);
  assert.equal(state.take("login",a).allowed,true);
  now+=58_999;assert.deepEqual(state.take(rule,a),{allowed:false,retryAfter:2});
  now+=1001;assert.equal(state.take(rule,a).allowed,true);
});
test("total cap cannot be bypassed by rotating sources or missing trusted headers",()=>{
  let now=0;
  const state=new LocalAdmission(()=>now),rule="registration";
  for(let i=0;i<admissionRules[rule].total;i++)assert.equal(state.take(rule,i%2===0?null:"source-"+i).allowed,true);
  assert.deepEqual(state.take(rule,"new"),{allowed:false,retryAfter:60});
  now+=60_000;assert.equal(state.take(rule,"new").allowed,true);
  const r=abuseResponse(admissionRejection({allowed:false,retryAfter:17})!);
  assert.equal(r.status,429);assert.equal(r.headers.get("retry-after"),"17");assert.match(r.headers.get("cache-control")??"",/no-store/);
});
test("only Vercel ingress IP; canonical IP keys, malformed or multi-valued ignored; no raw identifiers",()=>{
  const ip="203.0.113.9",key=admissionSource(header(ip),true);
  assert.match(key??"",/^[0-9a-f]{64}$/);assert.notEqual(key,ip);
  assert.equal(admissionSource(header(ip),false),null);
  assert.equal(admissionSource(new Headers({"x-forwarded-for":ip,"x-real-ip":ip}),true),null);
  assert.equal(admissionSource(header(ip+", 203.0.113.8"),true),null);
  assert.equal(admissionSource(header("fe80::1%eth0"),true),null);
  assert.equal(admissionSource(header("2001:DB8:0:0:0:0:0:1"),true),admissionSource(header("2001:db8::1"),true));
  assert.equal(admissionSource(header("::ffff:203.0.113.9"),true),key);
  assert.notEqual(admissionAccount(ip),key);
});
test("scope: only selected routes/methods, fixed buckets; public catalogue, content/SEO, withdrawal, editor untouched",()=>{
  assert.equal(entryPolicy("/api/analytics/page-view","POST")?.rule,"analytics");
  assert.equal(entryPolicy("/api/reader/notes","POST")?.jsonLimit,JSON_LIMITS.notes);
  assert.equal(entryPolicy("/api/reader/notes","DELETE")?.rule,"notesWrite");
  assert.equal(entryPolicy("/api/reader/notes","GET")?.rule,"notesRead");
  assert.equal(entryPolicy("/api/media/image","HEAD")?.rule,"privateMedia");
  assert.equal(entryPolicy("/api/payments/qr/any-id","GET")?.rule,"paymentQr");
  assert.deepEqual(entryPolicy("/api/payments/documents/one/receipt","GET"),entryPolicy("/api/payments/documents/two/confirmation","GET"));
  assert.equal(entryPolicy("/invite/example","GET")?.rule,"inviteLookup");
  for(const path of ["/login","/register","/forgot-password","/reset-password","/invite/example"])assert.equal(entryPolicy(path,"POST")?.formHint,JSON_LIMITS.authFormHint);
  for(const path of ["/api/media/catalogue","/gallery","/work/book","/reader/book","/robots.txt","/sitemap.xml","/api/member/works/book/append-blocks","/legal/withdrawal","/api/internal/editorial/ai-qa-jobs"])for(const method of ["GET","POST"])assert.equal(entryPolicy(path,method),null);
  assert.equal(entryPolicy("/register","GET"),null);
  assert.equal(entryPolicy("/api/analytics/page-view-other","POST"),null);
});
function jsonRequest(chunks:Uint8Array[],headers:HeadersInit={"content-type":"application/json"}){
  return new Request("https://example.invalid/api",{method:"POST",headers,body:new ReadableStream<Uint8Array>({
    start(controller){for(const chunk of chunks)controller.enqueue(chunk);controller.close();}
  }),duplex:"half"} as RequestInit);
}
const bytes=(s:string)=>new TextEncoder().encode(s);
test("JSON header and actual streaming bounds: unknown/forged size, media type, encoding, malformed UTF-8/JSON",async()=>{
  assert.equal(declaredLengthGuard(new Headers({"content-length":"123, 123"}),256)?.status,400);
  assert.equal(declaredLengthGuard(new Headers({"content-length":"999999999999999999999"}),256)?.status,413);
  assert.equal(jsonHeaderGuard(new Headers({"content-type":"text/plain"}),32)?.status,415);
  assert.equal(jsonHeaderGuard(new Headers({"content-type":"application/json","content-encoding":"gzip"}),32)?.status,415);
  const valid=await readBoundedJson(jsonRequest([bytes('{"x":'),bytes('"č"}')],{"content-type":"application/json; charset=utf-8"}),32);
  assert.deepEqual(valid,{ok:true,value:{x:"č"}});
  const forged=await readBoundedJson(jsonRequest([bytes("a".repeat(12)),bytes("x".repeat(24))],{"content-type":"application/json","content-length":"1"}),32);
  assert.deepEqual(forged,{ok:false,rejection:{status:413,code:"body_too_large"}});
  for(const invalid of ["null","[]","1","{broken"]){
    const r=await readBoundedJson(jsonRequest([bytes(invalid)]),32);
    assert.deepEqual(r,{ok:false,rejection:{status:400,code:"invalid_json"}});
  }
  const utf=await readBoundedJson(jsonRequest([new Uint8Array([0xc3,0x28])]),32);
  assert.equal(utf.ok,false);
  const hint=entryHeaderRejection(entryPolicy("/login","POST")!,new Headers({"content-length":"65537"}));
  assert.equal(hint?.status,413);
});
test("stalled body times out and cancel does not hang even if transport cleanup is pending",async()=>{
  let canceled=false;
  const req=new Request("https://example.invalid/api",{method:"POST",headers:{"content-type":"application/json"},body:new ReadableStream<Uint8Array>({cancel(){canceled=true;return new Promise(()=>{});}}),duplex:"half"} as RequestInit);
  const r=await readBoundedJson(req,32,20);
  assert.deepEqual(r,{ok:false,rejection:{status:408,code:"body_read_timeout"}});
  assert.equal(canceled,true);
});
test("telemetry accepts existing beacon, strips query and origin paths, rejects coerced or unsafe values",()=>{
  assert.deepEqual(parseAnalyticsInput({path:"/work/book?private=yes#fragment",sessionId:uuid,referrer:"https://www.google.cz/private?q=secret"}),{path:"/work/book",sessionId:uuid,referrer:"https://www.google.cz"});
  assert.deepEqual(parseAnalyticsInput({path:"/"}),{path:"/",sessionId:null,referrer:null});
  for(const payload of [{path:{}},{path:"/api/test"},{path:"//example"},{path:"/bad\\path"},{path:"/"+ "x".repeat(500)},{path:"/",sessionId:"arbitrary"},{path:"/",referrer:"javascript:void(0)"},{path:"/",referrer:"https://u:p@example.invalid"}])assert.equal(parseAnalyticsInput(payload),null);
});
test("notes accept the actual reader payload incl max Unicode text, ignore caller user identity, reject invalid identifiers/numbers",async()=>{
  const now="2026-12-29T10:00:00.000Z";
  const input={id:uuid,slug:"example-work",body:"😀".repeat(2000),title:"Test",progressPercent:42.5,scrollY:14,pageIndex:1,pageCount:4,color:"blue",layoutMode:"spread",createdAt:now,updatedAt:now,user_id:"forged"};
  const result=await readBoundedJson(jsonRequest([bytes(JSON.stringify(input))]),JSON_LIMITS.notes);
  assert(result.ok);
  const row=parseNoteInput(result.value,now);
  assert(row);assert.equal(row.body?.length,4000);assert.equal(row.progress_percent,42.5);assert.equal(row.page_index,1);assert(!("user_id" in row));
  for(const patch of [{id:"bad"},{slug:""},{slug:"x".repeat(241)},{progressPercent:101},{progressPercent:Infinity},{progressPercent:"99"},{scrollY:{}},{createdAt:"not-date"}])assert.equal(parseNoteInput({...input,...patch},now),null);
  assert.equal(parseNoteInput({...input,pageCount:2147483648},now)?.page_count,null);
  assert(validNoteId(uuid));assert(!validNoteSlug("a\0b"));
});
test("credential form fields reject duplicates, files and giant values; preserve normal credentials/return route",()=>{
  const form=new FormData();form.append("email","reader@example.invalid");form.append("password","normal pass");form.append("next","/checkout/review?review=test");
  assert.equal(readAuthField(form,"email"),"reader@example.invalid");assert.equal(readAuthField(form,"password"),"normal pass");assert.equal(readAuthField(form,"password_confirm"),"");
  assert.equal(safeAuthNext(readAuthField(form,"next")!),"/checkout/review?review=test");
  assert.match(authFailure("/login","rate_limited","/checkout"),/next=%2Fcheckout/);
  for(const v of ["//evil.invalid","/\\evil.invalid","https://evil.invalid","/\n/evil.invalid"])assert.equal(safeAuthNext(v),"");
  form.append("email","other@example.invalid");assert.equal(readAuthField(form,"email"),null);
  form.set("email",new Blob(["x"]),"x");assert.equal(readAuthField(form,"email"),null);
  form.set("password","x".repeat(4097));assert.equal(readAuthField(form,"password"),null);
});
