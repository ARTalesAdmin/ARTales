// Disposable loopback Supabase only; no production credentials or linked project.
import assert from "node:assert/strict";
import {readFileSync,writeFileSync,mkdtempSync,mkdirSync,copyFileSync,rmSync} from "node:fs";
import {spawnSync} from "node:child_process";
import {tmpdir} from "node:os";
import {join,resolve} from "node:path";
import {assertLedgerSourceMatch} from "../scripts/artales-migration-history.mjs";
assert.equal(process.env.ARTALES_LOCAL_C1_ONLY,"1");
const status=JSON.parse(readFileSync(process.env.ARTALES_LOCAL_SUPABASE_STATUS,"utf8"));
const db=new URL(status.DB_URL),api=new URL(status.API_URL);
assert.ok(["localhost","127.0.0.1"].includes(db.hostname));
assert.ok(["localhost","127.0.0.1"].includes(api.hostname));
assert.equal(db.username,"postgres");
assert.equal(db.pathname,"/postgres");
assert.ok(status.SERVICE_ROLE_KEY);
const migration="supabase/migrations/20261213073118_artales_qr_economic_integrity_v1.sql";
function run(bin,args,opts={}){
 const r=spawnSync(bin,args,{encoding:"utf8",timeout:120000,...opts});
 if(r.error||r.status!==0)throw Error(bin+" local fixture failed: "+String(r.stderr??"").replaceAll(db.toString(),"[local database URL]").slice(0,2000));
 return r.stdout.trim();
}
const psql=(args,opts={})=>run("psql",[db.toString(),"-X","-qAt","-v","ON_ERROR_STOP=1",...args],opts);
const query=s=>psql(["-c",s]);
const owner=JSON.parse(query("select json_build_object('role',current_user,'superuser',rolsuper) from pg_roles where rolname=current_user"));
assert.equal(owner.role,"postgres");assert.equal(owner.superuser,false,"must exercise non-superuser provider role");
// Standard local Supabase already provisions the three API roles.
const fixture=readFileSync("tests/db/artalesEconomicRpcFixture.sql","utf8").replace(/^create role (anon|authenticated|service_role) [^;]+;\n/gm,"");
psql(["-f","-"],{input:fixture.replaceAll("\\ir ../../","\\i ")});
// Reconstruct pre-existing production profile ACL in this synthetic fixture.
// Supabase default table grants differ from plain PG17. Leave provider defaults
// intact for newly created C1 objects so their actual revokes are still tested.
query("revoke insert,update on public.profiles from public,anon,authenticated; grant update(display_name) on public.profiles to authenticated");
assert.equal(query("select not has_table_privilege('anon','public.profiles','INSERT') and not has_table_privilege('anon','public.profiles','UPDATE') and not has_table_privilege('authenticated','public.profiles','INSERT') and not has_table_privilege('authenticated','public.profiles','UPDATE') and has_column_privilege('authenticated','public.profiles','display_name','UPDATE') and has_table_privilege('service_role','public.profiles','UPDATE')"),"t");
psql(["-1","-f","supabase/migrations/20261126125926_artales_economic_rpc_authority_v1.sql"]);
psql(["-1","-f","supabase/migrations/20261126131030_artales_economic_rpc_integrity_v1.sql"]);
const orderFixture=readFileSync("tests/db/artalesEconomicRpcC1aFixture.sql","utf8").split("-- 1 topup;")[0];
psql(["-f","-"],{input:orderFixture});
psql(["-f","tests/db/artalesEconomicRpcC1aCheckoutFixture.sql"]);
psql(["-f","tests/db/artalesEconomicRpcC1CanonicalFixture.sql"]);
const root=mkdtempSync(join(tmpdir(),"artales-c1-provider-"));
try {
 mkdirSync(join(root,"supabase","migrations"),{recursive:true});
 writeFileSync(join(root,"supabase","config.toml"),'project_id = "artales_c1_provider_fixture"\n');
 copyFileSync(resolve(migration),join(root,migration));
 run("npm",["exec","--yes","--package=supabase@2.122.0","--","supabase","db","push","--db-url",db.toString(),"--skip-vault","--output-format","json"],{cwd:root});
 const row=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='20261213073118'"));
 assertLedgerSourceMatch(row,readFileSync(migration,"utf8"));
 psql(["-f","tests/db/artalesEconomicRpcC1CutoverVerification.sql"]);
 psql(["-f","tests/db/artalesEconomicRpcC1CanonicalVerification.sql"]);
 query("notify pgrst, 'reload schema'");
 const user="c1000000-0000-4000-8000-000000000003";
 const actor="c1000000-0000-4000-8000-000000000001";
 const request=async (path,body,roleKey=status.SERVICE_ROLE_KEY)=>{
  const response=await fetch(api.origin+"/rest/v1/"+path,{method:"POST",headers:{apikey:roleKey,Authorization:"Bearer "+roleKey,"Content-Type":"application/json",Prefer:"return=representation"},body:JSON.stringify(body)});
  return {status:response.status,body:await response.json()};
 };
 // Use actual PostgREST argument names read from canonical function catalogue.
 async function rpc(name,args,key){
  const names=JSON.parse(query("select to_json(proargnames) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and proname='"+name+"'"));
  assert.equal(names.length,args.length);
  return request("rpc/"+name,Object.fromEntries(names.map((n,i)=>[n,args[i]])),key);
 }
 // Wait for actual schema-cache reload, not a production poll.
 let result;
 for(let i=0;i<10;i++){
  result=await rpc("artales_create_manual_qr_order",[user,"provider-c1-proof","credit_topup","credit_5","DE","sepa_qr","EUR",500,500,5,"Synthetic"]);
  if(result.status<300)break;
  if(result.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(result.status,200,JSON.stringify(result.body));
 assert.equal(result.body.code,"order_created");
 const o=result.body.order_id;
 const blocked=await request("orders",{user_id:user,provider:"manual_qr",status:"pending_payment",payment_status:"pending"});
 assert.ok(blocked.status>=400);
 assert.equal(blocked.body.code,"23514");
 const paid=await rpc("artales_fulfill_verified_payment",[o,"manual_qr","provider-c1-bank-proof",500,"EUR",actor]);
 assert.equal(paid.status,200,JSON.stringify(paid.body));assert.equal(paid.body.code,"fulfilled");
 const replay=await rpc("artales_fulfill_verified_payment",[o,"manual_qr","provider-c1-bank-proof",500,"EUR",actor]);
 assert.deepEqual(replay,paid);
 const correction=await rpc("artales_open_economic_correction",[o,actor,"admin_error"]);
 assert.equal(correction.status,200,JSON.stringify(correction.body));assert.equal(correction.body.code,"internal_corrected");
 const anon=await rpc("artales_create_manual_qr_order",[user,"provider-anon-denied","credit_topup","credit_5","DE","sepa_qr","EUR",500,500,5,"Synthetic"],status.ANON_KEY);
 assert.ok(anon.status>=400);
 console.log("PASS: actual local Supabase non-superuser migration, exact ledger, PostgREST canonical RPC and stale-write rejection");
}finally{rmSync(root,{recursive:true,force:true});}
