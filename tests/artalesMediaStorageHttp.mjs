// Real HTTP proof, only in a fresh loopback Supabase stack in isolated CI.
// No production credentials, no direct DML on storage tables, no linked project.
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {spawnSync} from "node:child_process";
import {randomUUID} from "node:crypto";
import {createClient} from "@supabase/supabase-js";

assert.equal(process.env.ARTALES_LOCAL_STORAGE_HTTP_ONLY,"1");
assert.ok(process.env.ARTALES_LOCAL_SUPABASE_STATUS);
const status=JSON.parse(readFileSync(process.env.ARTALES_LOCAL_SUPABASE_STATUS,"utf8"));
const api=new URL(status.API_URL);
const db=new URL(status.DB_URL);
assert.equal(api.protocol,"http:");
assert.ok(["localhost","127.0.0.1"].includes(api.hostname));
assert.ok(["localhost","127.0.0.1"].includes(db.hostname));
assert.ok(["postgresql:","postgres:"].includes(db.protocol));
assert.equal(db.pathname,"/postgres");
assert.ok(status.ANON_KEY || status.PUBLISHABLE_KEY);
assert.ok(status.SERVICE_ROLE_KEY || status.SECRET_KEY);
const origin=api.origin;
const options={auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}};
const client=(key)=>createClient(origin,key,options);
const anonymous=client(status.ANON_KEY || status.PUBLISHABLE_KEY);
const service=client(status.SERVICE_ROLE_KEY || status.SECRET_KEY);
const bucket="artales-images";
let passes=0;
function pass(label){passes++;console.log("PASS: "+label);}
function psql(args) {
  // Avoid printing the connection URL or local credentials on error.
  const r=spawnSync("psql",[db.toString(),"-X","-qAt","-v","ON_ERROR_STOP=1",...args],
    {encoding:"utf8",timeout:60000});
  if(r.error || r.status!==0) throw Error("local SQL failed: "+String(r.stderr??"").slice(0,1200));
  return r.stdout.trim();
}
function ok(result,label){
  assert.ifError(result.error);
  assert.ok(result.data!==null && result.data!==undefined,label);
  return result.data;
}
async function actor(role,active){
  const email=randomUUID()+"@artales-fixture.test";
  const password=randomUUID()+"Aa9!";
  const created=ok(await service.auth.admin.createUser({email,password,email_confirm:true}),"create synthetic identity");
  const uid=created.user.id;
  assert.match(uid,/^[0-9a-f-]{36}$/);
  if(role) psql(["-c","insert into public.profiles(id,role,is_active) values ('"+uid+"','"+role+"',"+active+")"]);
  const dbClient=client(status.ANON_KEY || status.PUBLISHABLE_KEY);
  ok(await dbClient.auth.signInWithPassword({email,password}),"synthetic sign in");
  return {db:dbClient,uid};
}
const publicPaths=[
  "works/public/cover/a.png",
  "authors/public/portrait/a.png",
  "collections/public/cover/a.png"
];
const privatePaths=[
  "works/draft/cover/b.png","works/archive/cover/c.png",
  "authors/hidden/portrait/b.png","collections/hidden/cover/b.png",
  "works/public/inline/inside.png","works/public/cover/old.png"
];
const allPaths=[...publicPaths,...privatePaths];
const png=Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0xkAAAAASUVORK5CYII=","base64");
const upload=(c,path,upsert=false)=>c.storage.from(bucket).upload(path,png,{contentType:"image/png",upsert});
async function download(c,path,allowed,label){
  const r=await c.storage.from(bucket).download(path);
  if(allowed){
    const data=ok(r,label);
    assert.deepEqual(Buffer.from(await data.arrayBuffer()),png,label);
  }else{
    assert.ok(r.error,label+" unexpectedly readable");
    assert.ok(!r.data,label+" unexpectedly returned bytes");
  }
  pass(label);
}
async function denyList(c,label){
  const r=await c.storage.from(bucket).list("works/public/cover");
  assert.ok(r.error || (Array.isArray(r.data)&&r.data.length===0),label);
  pass(label);
}
async function denySign(c,path,label){
  const r=await c.storage.from(bucket).createSignedUrl(path,60);
  assert.ok(r.error&&!r.data?.signedUrl,label);
  pass(label);
}
async function rawPublic(path,allowed,label){
  const url=origin+"/storage/v1/object/public/"+bucket+"/"+path.split("/").map(encodeURIComponent).join("/");
  const r=await fetch(url,{cache:"no-store"});
  if(allowed){assert.equal(r.status,200,label);assert.deepEqual(Buffer.from(await r.arrayBuffer()),png,label);}
  else{assert.ok(r.status>=400,label+" raw public URL returned "+r.status);}
  pass(label);
}
psql(["-f","tests/db/artalesMediaStorageHttpFixture.sql"]);
assert.equal(psql(["-c","select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='storage' and p.proname='allow_any_operation' and pg_get_function_identity_arguments(p.oid)='expected_operations text[]'"]),"1","provider operation helper must exist; do not mock");
pass("actual provider operation helper present");
const [admin,editor,reader,member,inactiveEditor,inactiveAdmin,missing]=await Promise.all([
  actor("admin",true),actor("editor",true),actor("reader",true),actor("member",true),
  actor("editor",false),actor("admin",false),actor(null,false)
]);
ok(await service.storage.createBucket(bucket,{public:true,fileSizeLimit:5242880,allowedMimeTypes:["image/png","image/jpeg","image/webp"]}),"synthetic image bucket");
for(const path of allPaths)ok(await upload(service,path),"seed synthetic raster");
ok(await service.storage.createBucket("artales-raw-snapshots",{public:false}),"synthetic snapshot bucket");
ok(await service.storage.from("artales-raw-snapshots").upload(publicPaths[0],png,{contentType:"image/png"}),"unrelated bucket fixture");
await rawPublic(privatePaths[0],true,"public bucket raw exposure before policy");
await download(anonymous,privatePaths[0],true,"authenticated endpoint legacy exposure");
const source="supabase/migrations/20261205134641_artales_media_storage_boundary_v1.sql";
psql(["-1","-f",source]);
// Verify the exact policy change took effect, without claiming downloads are
// protected while the bucket is still public. Supabase serves public buckets
// without RLS on BOTH public and authenticated download routes (observed).
const policyRows=JSON.parse(psql(["-c",`select jsonb_agg(to_jsonb(p) order by policyname) from pg_policies p where schemaname='storage' and tablename='objects' and policyname in ('Public can read ARTales images','Active editors can read ARTales images')`]));
assert.equal(policyRows.length,2);
const cataloguePolicy=policyRows.find(p=>p.policyname==="Public can read ARTales images");
assert.equal(cataloguePolicy.cmd,"SELECT");
assert.deepEqual([...cataloguePolicy.roles].sort(),["anon","authenticated"]);
assert.match(cataloguePolicy.qual,/allow_any_operation/);
assert.match(cataloguePolicy.qual,/works.*cover_image_path/s);
assert.match(cataloguePolicy.qual,/authors.*portrait_image_path/s);
assert.match(cataloguePolicy.qual,/collections.*cover_image_path/s);
const staffPolicy=policyRows.find(p=>p.policyname==="Active editors can read ARTales images");
assert.deepEqual(staffPolicy.roles,["authenticated"]);
assert.match(staffPolicy.qual,/is_active/);
pass("restrictive catalogue and active-staff policies read back");
await denyList(anonymous,"anon listing restricted by SQL before cutover");
await denySign(anonymous,privatePaths[0],"anon signing restricted by SQL before cutover");
await download(anonymous,publicPaths[0],true,"public reference still readable after SQL");
await rawPublic(privatePaths[0],true,"public URL bypass persists until bucket setting changes");
// The earlier run established authenticated download also bypasses this
// policy while public. Do not require that exposure as a future invariant;
// ALL negative download assertions below are mandatory AFTER private readback.

ok(await service.storage.updateBucket(bucket,{public:false,fileSizeLimit:5242880,allowedMimeTypes:["image/png","image/jpeg","image/webp"]}),"supported local Storage API cutover");
assert.equal(ok(await service.storage.getBucket(bucket),"bucket readback").public,false);
pass("private bucket readback");
for(const path of allPaths)await rawPublic(path,false,"old public route denied "+path);
for(const [label,c] of [
  ["guest",anonymous],["reader",reader.db],["member",member.db],
  ["inactive-editor",inactiveEditor.db],["inactive-admin",inactiveAdmin.db],["missing-profile",missing.db]
]){
  for(const path of publicPaths)await download(c,path,true,label+" catalogue "+path);
  for(const path of privatePaths)await download(c,path,false,label+" protected "+path);
  await denyList(c,label+" no list");
  await denySign(c,publicPaths[0],label+" no catalogue signed URL");
  await denySign(c,privatePaths[0],label+" no private signed URL");
  const r=await upload(c,"works/forbidden/cover/"+label+".png");
  assert.ok(r.error,label+" upload denied");
  pass(label+" upload denied");
}
for(const [label,c] of [["admin",admin.db],["editor",editor.db]]){
  for(const path of allPaths)await download(c,path,true,label+" preview "+path);
  const items=ok(await c.storage.from(bucket).list("works/draft/cover"),label+" recovery list");
  assert.ok(items.some(x=>x.name==="b.png"));
  pass(label+" recovery list");
  const newPath="works/draft/cover/"+label+"-new.png";
  ok(await upload(c,newPath),label+" upload");
  ok(await upload(c,newPath,true),label+" upsert");
  await download(c,newPath,true,label+" uploaded preview");
  await download(anonymous,newPath,false,label+" unsaved upload remains private");
}
await download(service,privatePaths[4],true,"trusted Reader delivery source");
const snapshotAdmin=await admin.db.storage.from("artales-raw-snapshots").download(publicPaths[0]);
assert.ok(snapshotAdmin.data&&!snapshotAdmin.error,"existing snapshot admin access");
assert.ok((await editor.db.storage.from("artales-raw-snapshots").download(publicPaths[0])).error,"existing snapshot editor denial");
pass("unrelated private bucket policy preserved");
psql(["-c","update public.works set status='draft' where id=1; update public.authors set is_public_visible=false where id=1; update public.collections set is_public_visible=false where id=1; update public.profiles set is_active=false where id='"+editor.uid+"'"]);
for(const path of publicPaths)await download(anonymous,path,false,"withdrawn public reference "+path);
await denyList(editor.db,"existing session deactivated editor denied list");
await download(editor.db,privatePaths[0],false,"existing session deactivated editor denied private");
psql(["-c","update public.works set status='published' where id=1; update public.authors set is_public_visible=true where id=1; update public.collections set is_public_visible=true where id=1"]);
for(const path of publicPaths)await download(anonymous,path,true,"republished reference "+path);
console.log("ARTALES_B2_STORAGE_HTTP_ISOLATED_PASS checks="+passes);
