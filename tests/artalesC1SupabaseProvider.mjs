// Disposable loopback Supabase only; no production credentials or linked project.
import assert from "node:assert/strict";
import {readFileSync,writeFileSync,mkdtempSync,mkdirSync,copyFileSync,rmSync,readdirSync} from "node:fs";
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
 if(r.error||r.status!==0){
  // Supabase JSON output carries the database error on stdout, while
  // progress is on stderr. Preserve both (bounded, loopback-only).
  const stdout=String(r.stdout??""),stderr=String(r.stderr??"");
  const redact=value=>value.replaceAll(db.toString(),"[local database URL]");
  const message=redact(stdout).slice(0,4000)+"\n"+redact(stderr).slice(0,2000);
  throw Error(bin+" local fixture failed: "+message);
 }
 return r.stdout.trim();
}
const psql=(args,opts={})=>run("psql",[db.toString(),"-X","-qAt","-v","ON_ERROR_STOP=1",...args],opts);
const query=s=>psql(["-c",s]);
const owner=JSON.parse(query("select json_build_object('role',current_user,'superuser',rolsuper) from pg_roles where rolname=current_user"));
assert.equal(owner.role,"postgres");assert.equal(owner.superuser,false,"must exercise non-superuser provider role");
// Standard local Supabase already provisions the three API roles.
const fixture=readFileSync("tests/db/artalesEconomicRpcFixture.sql","utf8").replace(/^create role (anon|authenticated|service_role) [^;]+;\n/gm,"");
// Match the existing production FK cleanup behavior in this synthetic fixture.
const productionFkFixture=fixture
 .replaceAll("user_id uuid not null references public.profiles(id)","user_id uuid not null references public.profiles(id) on delete cascade")
 .replaceAll("related_work_id uuid references public.works(id)","related_work_id uuid references public.works(id) on delete set null")
 .replace("work_id uuid references public.works(id),\n  entitlement_type","work_id uuid references public.works(id) on delete cascade,\n  entitlement_type")
 .replace("granted_by_user_id uuid references public.profiles(id),","granted_by_user_id uuid references public.profiles(id) on delete set null,");
psql(["-f","-"],{input:productionFkFixture.replaceAll("\\ir ../../","\\i ")});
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
 // All three fixture histories predate the atomic migration. The provider
 // database is disposable; do not copy any production customer data.
 const c2Fixture=readFileSync("tests/db/artalesEconomicRpcC2aFixture.sql","utf8");
 const c2Start=c2Fixture.indexOf("insert into public.profiles(id,role,is_active)");
 assert.ok(c2Start>=0);
 psql(["-f","-"],{input:c2Fixture.slice(c2Start)});
 psql(["-f","tests/db/artalesEconomicRpcC2bFixture.sql"]);
 psql(["-f","tests/db/artalesEconomicRpcC2cFixture.sql"]);
 // Use exactly one PostgreSQL statement, as with C1. The native CLI does
 // not guarantee an explicit transaction across multiple input statements.
 const parts=["a","b","c"].map(part=>readFileSync("tests/db/artalesEconomicRpcC2"+part+"Candidate.sql","utf8").trimEnd());
 const body=[
  "-- ARTales C2a-c: AT and member benefit provenance, complete balances and atomic grants.",
  "-- One atomic statement, for native CLI 2.122.0; no historical allocation inference.",
  "DO $artales_c2_atomic$",
  "BEGIN",
  "set local lock_timeout = '5s';",
  "lock table public.profiles in exclusive mode;",
  "lock table public.reader_credit_ledger,public.reader_member_unlock_ledger,public.reader_entitlements,public.reader_entitlement_requests in share row exclusive mode;",
  "if not exists(select 1 from supabase_migrations.schema_migrations where version='20261213073118')",
  "  or not coalesce((select 'application_name=artales_c1_qr_rpc_scope'=any(proconfig) from pg_proc where oid='public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure),false)",
  "then raise exception 'C2 requires applied C1 and its writer scope'; end if;",
  "if exists(select 1 from public.reader_credit_ledger where credit_type='at_credit' group by user_id having sum(amount)<0)",
  "  or exists(select 1 from public.reader_member_unlock_ledger group by user_id having sum(amount)<0)",
  "then raise exception 'C2 requires nonnegative historical balances'; end if;",
  ...parts,
  "END;",
  "$artales_c2_atomic$;",
  ""
 ].join("\n");
 const sourceDir=resolve("supabase/migrations");
 const suffix="_artales_credit_provenance_v1.sql";
 const committed=readdirSync(sourceDir).filter(name=>name.endsWith(suffix));
 assert.ok(committed.length<=1,"ambiguous canonical C2 filename");
 const cliArgs=["exec","--yes","--package=supabase@2.122.0","--","supabase"];
 const cli=(args)=>run("npm",[...cliArgs,...args],{cwd:root});
 const stageDir=join(root,"supabase","migrations");
 let c2Name;
 if(committed.length===1){
  c2Name=committed[0];
  assert.equal(readFileSync(join(sourceDir,c2Name),"utf8"),body,"committed C2 differs from tested candidates");
  copyFileSync(join(sourceDir,c2Name),join(stageDir,c2Name));
 }else{
  cli(["migration","new","--help"]);
  cli(["migration","new","artales_credit_provenance_v1"]);
  const generated=readdirSync(stageDir).filter(name=>name.endsWith(suffix));
  assert.equal(generated.length,1);
  c2Name=generated[0];
  writeFileSync(join(stageDir,c2Name),body);
 }
 assert.match(c2Name,/^\d{14}_artales_credit_provenance_v1\.sql$/);
 const version=c2Name.slice(0,14);
 assert.ok(version>"20261213073118");
 const snapshot=()=>query("select json_build_array("+["profiles","reader_credit_ledger","reader_member_unlock_ledger","reader_entitlements","reader_entitlement_requests","orders","order_items"].map(t=>"(select md5(coalesce(jsonb_agg(to_jsonb(x)-'economic_review_result' order by id)::text,'[]')) from public."+t+" x)").join(",")+")");
 const priorSnapshot=snapshot();
 const c1Before=query("select pg_get_functiondef('public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure)");
 // Late failure at C2c after the allocation and benefit definitions.
 // The local fixture's injected duplicate column is never in the release.
 query("alter table public.reader_entitlement_requests add column economic_review_result jsonb");
 const pushArgs=["db","push","--db-url",db.toString(),"--skip-vault","--output-format","json"];
 // Use the ordinary CLI error rendering for the intentional failure.
 // The success path below still uses the production JSON invocation.
 const rejectArgs=pushArgs.slice(0,-2);
 assert.throws(()=>cli(rejectArgs),/column "economic_review_result" of relation "reader_entitlement_requests" already exists/);
 console.log("PASS: native CLI reports the injected late duplicate-column failure");
 assert.equal(query("select not exists(select 1 from pg_namespace where nspname='artales_economic_private') and to_regprocedure('public.artales_read_wallet_totals(uuid)') is null and not exists(select 1 from supabase_migrations.schema_migrations where version='"+version+"')"),"t");
 assert.equal(query("select pg_get_functiondef('public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure)"),c1Before);
 assert.equal(snapshot(),priorSnapshot);
 query("alter table public.reader_entitlement_requests drop column economic_review_result");
 cli(pushArgs);
 assert.equal(snapshot(),priorSnapshot,"C2 changed existing economic records");
 const c2Row=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+version+"'"));
 assert.equal(c2Row.statementCount,1);
 assertLedgerSourceMatch(c2Row,body);
 const out=process.env.ARTALES_C2_CANONICAL_ARTIFACT_DIR;
 if(out){mkdirSync(out,{recursive:true});copyFileSync(join(stageDir,c2Name),join(out,c2Name));}
 console.log("PASS: atomic native C2 migration, late failure rollback, original rows preserved, exact single ledger statement: "+c2Name);
 psql(["-f","tests/db/artalesEconomicRpcC2aVerification.sql"]);
 psql(["-f","tests/db/artalesEconomicRpcC2bVerification.sql"]);
 psql(["-f","tests/db/artalesEconomicRpcC2cVerification.sql"]);
 assert.equal(query("select 'application_name=artales_c1_qr_rpc_scope'=any(proconfig) from pg_proc where oid='public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure"),"t");
 query("notify pgrst, 'reload schema'");
 const c2User="c2300000-0000-4000-8000-000000000003";
 const args={p_user_id:c2User,p_tier:"basic",p_price_at:2,p_member_unlocks:2,p_bonus_at:0,p_library_access:false,p_request_id:"c2340000-0000-4000-8000-000000000001"};
 const membership=await request("rpc/activate_reader_membership_with_credits",args);
 assert.equal(membership.status,200,JSON.stringify(membership.body));
 assert.equal(membership.body.code,"activated");
 assert.ok(membership.body.debit_id&&membership.body.entitlement_id&&membership.body.allowance_id);
 assert.deepEqual(await request("rpc/activate_reader_membership_with_credits",args),membership);
 const unlock=await rpc("use_member_online_unlock",[c2User,"22222222-2222-4222-8222-222222222222"]);
 assert.equal(unlock.status,200,JSON.stringify(unlock.body));
 assert.equal(unlock.body.code,"member_unlock_used");
 assert.ok(unlock.body.debit_id&&unlock.body.entitlement_id);
 const denial=await request("rpc/activate_reader_membership_with_credits",args,status.ANON_KEY);
 assert.ok(denial.status>=400);
 console.log("PASS: C2a/b candidate applied under actual local Supabase role after exact C1; allocation and benefit tests, real PostgREST membership/replay/unlock, C1 correction scope and anonymous denial");
 // Existing application reads and RPC signatures stay operational; only
 // stale internal manual writes fail closed after the atomic C2 cutover.
 query("notify pgrst, 'reload schema'");
 const large="c2400000-0000-4000-8000-000000000005";
 const editor="c2400000-0000-4000-8000-000000000001";
 let totals;
 for(let i=0;i<10;i++){
  totals=await rpc("artales_read_wallet_totals",[large]);
  if(totals.status<300||totals.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(totals.status,200,JSON.stringify(totals.body));
 assert.equal(totals.body.at_credit_balance,"1098");
 assert.equal(totals.body.member_unlock_balance,"1102");
 assert.equal(totals.body.patronage_total_at,"1008");
 const book="22222222-2222-4222-8222-222222222222";
 const staleGrant=await request("reader_entitlements",{user_id:large,work_id:book,entitlement_type:"online_read",source:"manual_grant"});
 assert.equal(staleGrant.body.code,"23514");
 const recommendation=await rpc("artales_request_online_read_grant",[editor,large,book,"Provider proof"]);
 assert.equal(recommendation.status,200,JSON.stringify(recommendation.body));
 assert.equal(recommendation.body.code,"request_created");
 const reviewArgs=[actor,recommendation.body.request_id,"approved","Provider proof"];
 const review=await rpc("artales_review_entitlement_request",reviewArgs);
 assert.equal(review.status,200,JSON.stringify(review.body));
 assert.equal(review.body.code,"approved");
 assert.equal(review.body.grant_outcome,"granted");
 assert.deepEqual(await rpc("artales_review_entitlement_request",reviewArgs),review);
 const other=await rpc("artales_review_entitlement_request",[actor,recommendation.body.request_id,"rejected","Provider proof"]);
 assert.equal(other.body.code,"request_already_reviewed");
 const forbidden=await rpc("artales_read_wallet_totals",[large],status.ANON_KEY);
 assert.ok(forbidden.status>=400);
 console.log("PASS: C2c provider-local exact wallet totals beyond API page limits, stale grant denied, real recommendation and atomic review/replay/conflict, anonymous denial");
 psql(["-f","tests/db/artalesEconomicRpcC2RetentionVerification.sql"]);
 const inboxFixture=readFileSync("tests/db/artalesEconomicRpcC4aFixture.sql","utf8");
 const inboxStart=inboxFixture.indexOf("alter table public.profiles add column profile_completed_at");
 assert.ok(inboxStart>=0);
 query("revoke select on public.profiles from public,anon,authenticated");
 psql(["-f","-"],{input:inboxFixture.slice(inboxStart)});
 psql(["-1","-f","tests/db/artalesEconomicRpcC4aCandidate.sql"]);
 psql(["-f","tests/db/artalesEconomicRpcC4aVerification.sql"]);
 console.log("PASS: Inbox and explicit contact preference under actual local Supabase role and native auth.uid");
}finally{rmSync(root,{recursive:true,force:true});}
