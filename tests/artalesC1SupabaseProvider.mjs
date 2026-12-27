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
const orderFixture=readFileSync("tests/db/artalesEconomicRpcC1aFixture.sql","utf8").split("-- 1 topup;")[0]
 .replace("user_id uuid references public.profiles(id)","user_id uuid references public.profiles(id) on delete set null");
psql(["-f","-"],{input:orderFixture});
psql(["-f","-"],{input:readFileSync("tests/db/artalesEconomicRpcC1aCheckoutFixture.sql","utf8")
 .replace("user_id uuid references public.profiles(id)","user_id uuid references public.profiles(id) on delete set null")});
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
 // Reproduce production table-level SELECT, rather than stripping the legacy
 // grant before the test (the original fixture masked the C4a APPLY failure).
 psql(["-f","-"],{input:inboxFixture.slice(inboxStart)});
 const legacyProfileACL=query("select relacl::text from pg_class where oid='public.profiles'::regclass");
 const anonProfileColumns=()=>query("select json_agg(attname order by attnum)::text from pg_attribute where attrelid='public.profiles'::regclass and attnum>0 and not attisdropped and has_column_privilege('anon',attrelid,attnum,'SELECT')");
 const legacyAnonColumns=anonProfileColumns();
 assert.equal(query("select has_table_privilege('anon','public.profiles','SELECT') and has_table_privilege('authenticated','public.profiles','SELECT') and not has_table_privilege('authenticated','public.profiles','UPDATE')"),"t");
 // Generate the only canonical C4a migration with the pinned native CLI.
 // Test the same single-statement body on the real non-superuser local provider.
 const c4body=[
  "-- ARTales C4a: own-account Inbox and explicit contact channel.",
  "-- One atomic statement, for native CLI 2.122.0; no email or economic effect.",
  "DO $artales_c4a_atomic$",
  "BEGIN",
  "set local lock_timeout = '5s';",
  "lock table public.profiles in share row exclusive mode;",
  "if not exists(select 1 from supabase_migrations.schema_migrations where version='20261213113818')",
  "  or to_regnamespace('artales_economic_private') is null",
  "  or to_regprocedure('public.artales_read_wallet_totals(uuid)') is null",
  "  or not coalesce((select relrowsecurity from pg_class where oid='public.profiles'::regclass),false)",
  "then raise exception 'C4a requires applied C2 and profile RLS'; end if;",
  readFileSync("tests/db/artalesEconomicRpcC4aCandidate.sql","utf8").trimEnd(),
  "END;",
  "$artales_c4a_atomic$;",
  ""
 ].join("\n");
 const c4Suffix="_artales_inbox_contact_preference_v1.sql";
 const c4Committed=readdirSync(sourceDir).filter(name=>name.endsWith(c4Suffix));
 assert.ok(c4Committed.length<=1,"ambiguous canonical C4a migration");
 let c4Name;
 if(c4Committed.length===1){
  c4Name=c4Committed[0];
  assert.equal(readFileSync(join(sourceDir,c4Name),"utf8"),c4body,"committed C4a differs from tested candidate");
  copyFileSync(join(sourceDir,c4Name),join(stageDir,c4Name));
 }else{
  cli(["migration","new","--help"]);
  cli(["migration","new","artales_inbox_contact_preference_v1"]);
  const generated=readdirSync(stageDir).filter(name=>name.endsWith(c4Suffix));
  assert.equal(generated.length,1);
  c4Name=generated[0];
  writeFileSync(join(stageDir,c4Name),c4body);
 }
 assert.match(c4Name,/^\d{14}_artales_inbox_contact_preference_v1\.sql$/);
 const c4Version=c4Name.slice(0,14);
 assert.ok(c4Version>"20261213113818");
 const inboxSnapshot=()=>query("select json_build_array("+["profiles","reader_credit_ledger","reader_member_unlock_ledger","reader_entitlements","reader_entitlement_requests","orders","order_items"].map(t=>"(select md5(coalesce(jsonb_agg(to_jsonb(x)-'preferred_contact_channel' order by id)::text,'[]')) from public."+t+" x)").join(",")+")");
 const inboxBefore=inboxSnapshot();
 // Force a late DDL collision, after profile changes, tables and welcome backfill.
 query("create function public.artales_mark_inbox_read(uuid) returns jsonb language sql as $$ select '{}'::jsonb $$");
 assert.throws(()=>cli(rejectArgs),/function "artales_mark_inbox_read" already exists with same argument types/);
 assert.equal(query("select to_regclass('public.artales_inbox_messages') is null and to_regclass('public.artales_inbox_read_receipts') is null and not exists(select 1 from information_schema.columns where table_schema='public' and table_name='profiles' and column_name='preferred_contact_channel') and not exists(select 1 from pg_trigger where tgname='artales_inbox_welcome_after_profile') and not exists(select 1 from supabase_migrations.schema_migrations where version='"+c4Version+"')"),"t");
 assert.equal(inboxSnapshot(),inboxBefore,"failed C4a modified existing rows");
 assert.equal(query("select relacl::text from pg_class where oid='public.profiles'::regclass"),legacyProfileACL,"failed C4a changed legacy profile ACL");
 assert.equal(anonProfileColumns(),legacyAnonColumns,"failed C4a changed legacy column rights");
 query("drop function public.artales_mark_inbox_read(uuid)");
 cli(pushArgs);
 assert.equal(inboxSnapshot(),inboxBefore,"C4a modified existing profile or economic rows");
 assert.equal(anonProfileColumns(),legacyAnonColumns,"C4a changed anonymous read scope of pre-existing columns");
 assert.equal(query("select not has_table_privilege('anon','public.profiles','SELECT') and not has_column_privilege('anon','public.profiles','preferred_contact_channel','SELECT,UPDATE') and has_table_privilege('authenticated','public.profiles','SELECT') and has_column_privilege('authenticated','public.profiles','preferred_contact_channel','UPDATE') and not has_column_privilege('authenticated','public.profiles','role','UPDATE')"),"t");
 console.log("PASS: production legacy table SELECT narrowed to original columns only; authenticated ACL preserved");
 const c4Row=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+c4Version+"'"));
 assert.equal(c4Row.statementCount,1);
 assertLedgerSourceMatch(c4Row,c4body);
 const c4Out=process.env.ARTALES_C4A_CANONICAL_ARTIFACT_DIR;
 if(c4Out){mkdirSync(c4Out,{recursive:true});copyFileSync(join(stageDir,c4Name),join(c4Out,c4Name));}
 console.log("PASS: atomic native C4a, late collision rollback, original rows preserved, exact single ledger statement: "+c4Name);
 psql(["-f","tests/db/artalesEconomicRpcC4aVerification.sql"]);
 console.log("PASS: Inbox and explicit contact preference under actual local Supabase role and native auth.uid");
 // Two real local Auth sessions (synthetic only), no privileged API client
 // used for account reads or writes. Never print tokens or password.
 async function localAuthAccount(label){
  const email="c4a-"+label+"@example.com",password="Disposable-C4a-Only-2026!";
  const created=await fetch(api.origin+"/auth/v1/admin/users",{method:"POST",headers:{apikey:status.SERVICE_ROLE_KEY,Authorization:"Bearer "+status.SERVICE_ROLE_KEY,"Content-Type":"application/json"},body:JSON.stringify({email,password,email_confirm:true})});
  assert.ok(created.ok,"local synthetic Auth user creation failed: "+created.status);
  const u=await created.json();
  assert.match(u.id,/^[0-9a-f-]{36}$/i);
  query("insert into public.profiles(id,role,is_active,profile_completed_at) values ('"+u.id+"','reader',true,now())");
  const signed=await fetch(api.origin+"/auth/v1/token?grant_type=password",{method:"POST",headers:{apikey:status.ANON_KEY,"Content-Type":"application/json"},body:JSON.stringify({email,password})});
  assert.ok(signed.ok,"local synthetic sign-in failed: "+signed.status);
  const session=await signed.json();
  assert.ok(session.access_token);
  return {id:u.id,token:session.access_token};
 }
 const first=await localAuthAccount("first"),second=await localAuthAccount("second");
 async function own(account,path,method="GET",body){
  const res=await fetch(api.origin+"/rest/v1/"+path,{method,headers:{apikey:status.ANON_KEY,Authorization:"Bearer "+account.token,"Content-Type":"application/json",Prefer:"return=representation"},...(body===undefined?{}:{body:JSON.stringify(body)})});
  const data=await res.json();
  return {status:res.status,body:data};
 }
 query("notify pgrst, 'reload schema'");
 let ownPage;
 for(let i=0;i<10;i++){
  ownPage=await own(first,"rpc/artales_read_inbox","POST",{p_before_at:null,p_before_id:null,p_limit:20});
  if(ownPage.status<300||ownPage.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(ownPage.status,200,JSON.stringify(ownPage.body));
 assert.equal(ownPage.body.ok,true);
 assert.equal(ownPage.body.messages.length,1);
 const message=ownPage.body.messages[0].id;
 const secondPage=await own(second,"rpc/artales_read_inbox","POST",{p_before_at:null,p_before_id:null,p_limit:20});
 assert.equal(secondPage.status,200);
 assert.equal(secondPage.body.messages.length,1);
 assert.notEqual(secondPage.body.messages[0].id,message);
 const noCross=await own(second,"rpc/artales_mark_inbox_read","POST",{p_message_id:message});
 assert.equal(noCross.body.ok,false);
 const receipt=await own(first,"rpc/artales_mark_inbox_read","POST",{p_message_id:message});
 assert.equal(receipt.status,200);
 assert.equal(receipt.body.ok,true);
 assert.deepEqual(await own(first,"rpc/artales_mark_inbox_read","POST",{p_message_id:message}),receipt);
 const unread=await own(first,"rpc/artales_inbox_summary","POST",{});
 assert.equal(unread.body.unread,"0");
 const ownPath="profiles?id=eq."+first.id+"&select=preferred_contact_channel";
 const initial=await own(first,ownPath);
 assert.deepEqual(initial.body,[{preferred_contact_channel:null}]);
 const confirm=await own(first,ownPath+"&preferred_contact_channel=is.null","PATCH",{preferred_contact_channel:"inbox"});
 assert.deepEqual(confirm.body,[{preferred_contact_channel:"inbox"}]);
 const stale=await own(first,ownPath+"&preferred_contact_channel=is.null","PATCH",{preferred_contact_channel:"email"});
 assert.deepEqual(stale.body,[]);
 const cross=await own(second,ownPath,"PATCH",{preferred_contact_channel:"email"});
 assert.deepEqual(cross.body,[]);
 const settings=await own(first,ownPath,"PATCH",{preferred_contact_channel:"email"});
 assert.deepEqual(settings.body,[{preferred_contact_channel:"email"}]);
 const guest=await request("rpc/artales_inbox_summary",{},status.ANON_KEY);
 assert.ok(guest.status>=400);
 const anonymous={token:status.ANON_KEY};
 const anonOld=await own(anonymous,"profiles?select=id,role,is_active");
 assert.equal(anonOld.status,200,JSON.stringify(anonOld.body));
 assert.deepEqual(anonOld.body,[]);
 const anonNew=await own(anonymous,"profiles?select=preferred_contact_channel");
 assert.ok(anonNew.status>=400,"anonymous preference column exposed");
 const catalogue=await own(anonymous,"ci_c4a_public_catalogue?select=id&order=id");
 assert.equal(catalogue.status,200,JSON.stringify(catalogue.body));
 assert.deepEqual(catalogue.body,[{id:1}]);
 console.log("PASS: actual Auth sign-in and PostgREST own Inbox/read receipt, cross-account rejection, preference confirmation, stale-device guard and settings change; legacy anonymous profile columns and public catalogue policy preserved");

 // Manual customer care uses exact additive SQL after C4a on the same local provider.
 const careName="20261223121905_customer_support_v1.sql";
 const careBody=readFileSync(join(sourceDir,careName),"utf8");
 const careBefore=inboxSnapshot();
 copyFileSync(join(sourceDir,careName),join(stageDir,careName));
 cli(pushArgs);
 const careRow=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='20261223121905'"));
 assert.equal(careRow.statementCount,1);
 assertLedgerSourceMatch(careRow,careBody);
 psql(["-f","tests/db/artalesEconomicRpcCustomerCareVerification.sql"]);
 assert.equal(inboxSnapshot(),careBefore,"Manual case effects modified economic or profile rows");
 query("notify pgrst, 'reload schema'");
 const careId="c4200000-0000-4000-8000-000000000010", eventId="c4200000-0000-4000-8000-000000000011";
 const careActor="c4100000-0000-4000-8000-000000000003";
 const createArgs=[careActor,careId,first.id,null,"technical","Synthetic customer support"];
 let createdCase;
 for(let i=0;i<10;i++){
  createdCase=await rpc("artales_create_customer_case",createArgs);
  if(createdCase.status<300||createdCase.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(createdCase.status,200,JSON.stringify(createdCase.body));
 assert.equal(createdCase.body,careId);
 const wrongOrder=await rpc("artales_create_customer_case",[careActor,"c4200000-0000-4000-8000-000000000012",first.id,o,"payment","Wrong customer order"]);
 assert.ok(wrongOrder.status>=400,"Cross-customer order link accepted");
 const caseRead=await own(first,"artales_customer_cases?select=id");
 assert.ok(caseRead.status>=400,"Reader accessed internal cases");
 const caseReadAnon=await own(anonymous,"artales_customer_case_events?select=id");
 assert.ok(caseReadAnon.status>=400,"Anon accessed internal events");
 const denied=await own(first,"rpc/artales_create_customer_case","POST",{p_actor:careActor,p_request:careId,p_user:first.id,p_order:null,p_category:"technical",p_description:"Synthetic"});
 assert.ok(denied.status>=400,"Reader invoked admin mutation");
 const eventArgs=[careActor,eventId,first.id,careId,0,"inbox","Synthetic support reply",null,"Support",null,null,null,null,true,null];
 const [sent,concurrentReplay]=await Promise.all([rpc("artales_append_customer_case_event",eventArgs),rpc("artales_append_customer_case_event",eventArgs)]);
 assert.equal(sent.status,200,JSON.stringify(sent.body));
 assert.equal(sent.body,eventId);
 assert.deepEqual(concurrentReplay,sent);
 assert.deepEqual(await rpc("artales_append_customer_case_event",eventArgs),sent);
 const sentPage=await own(first,"rpc/artales_read_inbox","POST",{p_before_at:null,p_before_id:null,p_limit:20});
 assert.equal(sentPage.status,200);
 const support=sentPage.body.messages.filter(m=>m.category==="support");
 assert.equal(support.length,1);
 assert.match(support[0].body_cs,new RegExp(careId));
 const otherPage=await own(second,"rpc/artales_read_inbox","POST",{p_before_at:null,p_before_id:null,p_limit:20});
 assert.equal(otherPage.body.messages.some(m=>m.id===support[0].id),false);
 const supportRead=await own(first,"rpc/artales_mark_inbox_read","POST",{p_message_id:support[0].id});
 assert.equal(supportRead.body.ok,true);
 assert.equal(query("select revision from public.artales_customer_cases where id='"+careId+"'"),"1");
 assert.equal(inboxSnapshot(),careBefore,"Inbox delivery changed profile or economic records");
 console.log("PASS: exact manual customer care migration, real Auth scope, idempotent delivery and manual evidence; no economic effects");
 // C3 is additive and closed: exact canonical migration on this disposable
 // non-superuser provider. No real merchant documents, orders or credentials.
 const c3Name="20261225170506_artales_qr_contract_evidence_v1.sql";
 const c3Version=c3Name.slice(0,14),c3Body=readFileSync(join(sourceDir,c3Name),"utf8");
 const c3Prior=JSON.stringify([snapshot(),inboxSnapshot(),query("select md5(coalesce(jsonb_agg(to_jsonb(p) order by id)::text,'[]')) from public.purchase_intents p")]);
 const c3Snapshot=()=>JSON.stringify([snapshot(),inboxSnapshot(),query("select md5(coalesce(jsonb_agg(to_jsonb(p) order by id)::text,'[]')) from public.purchase_intents p")]);
 copyFileSync(join(sourceDir,c3Name),join(stageDir,c3Name));
 // Near-final CREATE FUNCTION deliberately collides: no partial legal schema or ledger row may survive.
 query("create function public.artales_read_own_qr_contract_review(uuid,uuid) returns jsonb language sql as 'select null::jsonb'");
 assert.throws(()=>cli(rejectArgs),/artales_read_own_qr_contract_review/);
 assert.equal(query("select to_regnamespace('artales_legal_private') is null and not exists(select 1 from supabase_migrations.schema_migrations where version='"+c3Version+"')"),"t");
 assert.equal(c3Snapshot(),c3Prior);
 query("drop function public.artales_read_own_qr_contract_review(uuid,uuid)");
 cli(pushArgs);
 assert.equal(c3Snapshot(),c3Prior,"C3 changed existing profile/economic rows");
 const c3Row=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+c3Version+"'"));
 assert.equal(c3Row.statementCount,1);
 assertLedgerSourceMatch(c3Row,c3Body);
 const docName="20261225180203_artales_qr_issued_documents_v1.sql",docVersion=docName.slice(0,14);
 const docBody=readFileSync(join(sourceDir,docName),"utf8");
 copyFileSync(join(sourceDir,docName),join(stageDir,docName));
 query("create function public.artales_read_own_qr_issued_document(uuid,uuid,text) returns jsonb language sql as 'select null::jsonb'");
 assert.throws(()=>cli(rejectArgs),/artales_read_own_qr_issued_document/);
 assert.equal(query("select to_regclass('artales_legal_private.qr_issued_documents') is null and not exists(select 1 from supabase_migrations.schema_migrations where version='"+docVersion+"')"),"t");
 assert.equal(c3Snapshot(),c3Prior);
 query("drop function public.artales_read_own_qr_issued_document(uuid,uuid,text)");
 cli(pushArgs);
 assert.equal(c3Snapshot(),c3Prior,"C3a.3 changed existing profile/economic rows");
 const docRow=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+docVersion+"'"));
 assert.equal(docRow.statementCount,1);
 assertLedgerSourceMatch(docRow,docBody);
 psql(["-f","tests/db/artalesEconomicRpcC3Verification.sql"]);
 psql(["-f","tests/db/artalesEconomicRpcC3DocumentsVerification.sql"]);
 query("notify pgrst, 'reload schema'");
 const c3Review=JSON.parse(query("select jsonb_build_object('id',id,'user_id',user_id,'review_digest',review_digest,'offer',offer,'locale',locale) from artales_legal_private.qr_reviews where request_key='c3-concurrent'"));
 let c3Read;
 for(let i=0;i<10;i++){
   c3Read=await rpc("artales_read_own_qr_contract_review",[c3Review.user_id,c3Review.id]);
   if(c3Read.status<300||c3Read.body.code!=="PGRST202")break;
   await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(c3Read.status,200,JSON.stringify(c3Read.body));
 assert.equal(c3Read.body.code,"review_prepared");
 const c3ConfirmArgs=[c3Review.user_id,c3Review.id,c3Review.review_digest,c3Review.offer,true,true];
 const [c3Confirmed,c3Replayed]=await Promise.all([rpc("artales_confirm_qr_contract_review",c3ConfirmArgs),rpc("artales_confirm_qr_contract_review",c3ConfirmArgs)]);
 assert.equal(c3Confirmed.status,200,JSON.stringify(c3Confirmed.body));
 assert.equal(c3Confirmed.body.code,"order_confirmed");
 assert.equal(c3Confirmed.body.review_id,c3Review.id);
 assert.equal(c3Confirmed.body.review_digest,c3Review.review_digest);
 assert.deepEqual(c3Confirmed.body.offer,c3Review.offer);
 assert.equal(c3Confirmed.body.locale,c3Review.locale);
 assert.deepEqual(c3Replayed,c3Confirmed);
 assert.deepEqual(await rpc("artales_read_own_qr_contract_review",[c3Review.user_id,c3Review.id]),c3Confirmed);
 assert.deepEqual(await rpc("artales_prepare_qr_contract_review",[c3Review.user_id,"c3-concurrent",c3Review.locale,c3Review.offer]),c3Confirmed);
 assert.equal((await rpc("artales_read_own_qr_contract_review",[first.id,c3Review.id])).body.code,"review_unavailable");
 assert.ok((await rpc("artales_confirm_qr_contract_review",c3ConfirmArgs,status.ANON_KEY)).status>=400);
 assert.ok((await own(first,"rpc/artales_read_own_qr_contract_review","POST",{p_user_id:c3Review.user_id,p_review_id:c3Review.id})).status>=400);
 const bypass=await rpc("artales_create_manual_qr_order",[c3Review.user_id,"ci-c3-direct-bypass","credit_topup","credit_5","DE","sepa_qr","EUR",500,500,5,"Synthetic"]);
 assert.ok(bypass.status>=400,"old writer bypassed deferred evidence constraint");
 assert.equal(bypass.body.code,"23514");
 assert.equal(query("select count(*) from public.orders where metadata->>'idempotency_key'='ci-c3-direct-bypass'"),"0");
 assert.equal(query("select count(*) from public.orders where metadata->>'idempotency_key'='c3-concurrent'"),"1");
 assert.equal(query("select count(*) from artales_legal_private.qr_confirmations where review_id='"+c3Review.id+"'"),"1");
 assert.equal(query("select count(*) from public.reader_credit_ledger where metadata->>'order_id'='"+c3Confirmed.body.order_id+"'"),"0");
 const docArgs=[c3Review.user_id,c3Confirmed.body.order_id,"contract_confirmation"];
 const ownedDoc=await rpc("artales_read_own_qr_issued_document",docArgs);
 assert.equal(ownedDoc.status,200,JSON.stringify(ownedDoc.body));
 assert.equal(ownedDoc.body.kind,"contract_confirmation");
 assert.equal(ownedDoc.body.order_id,c3Confirmed.body.order_id);
 assert.equal((await rpc("artales_read_own_qr_issued_document",[first.id,c3Confirmed.body.order_id,"contract_confirmation"])).body.code,"document_unavailable");
 assert.equal((await rpc("artales_read_own_qr_issued_document",[c3Review.user_id,c3Confirmed.body.order_id,"payment_receipt"])).body.code,"document_unavailable");
 assert.ok((await rpc("artales_read_own_qr_issued_document",docArgs,status.ANON_KEY)).status>=400);
 assert.ok((await own(first,"rpc/artales_read_own_qr_issued_document","POST",{p_user_id:c3Review.user_id,p_order_id:c3Confirmed.body.order_id,p_kind:"contract_confirmation"})).status>=400);
 assert.equal(query("select count(*) from artales_legal_private.qr_issued_documents where order_id='"+c3Confirmed.body.order_id+"'"),"1");
 console.log("PASS: exact atomic C3 and C3a.3 migration, non-superuser rollback, real PostgREST confirmed replay/concurrency, sealed document and browser denial, legacy bypass denial and no payment side effect");

 // C3b: notice intake is append-only, with no economic changes.
 const withdrawalName="20261225191652_artales_withdrawal_intake_v1.sql",withdrawalVersion=withdrawalName.slice(0,14);
 const withdrawalBody=readFileSync(join(sourceDir,withdrawalName),"utf8"),withdrawalPrior=c3Snapshot();
 copyFileSync(join(sourceDir,withdrawalName),join(stageDir,withdrawalName));
 query("create function public.artales_admin_withdrawals(uuid,uuid,integer) returns jsonb language sql as 'select null::jsonb'");
 assert.throws(()=>cli(rejectArgs),/artales_admin_withdrawals/);
 assert.equal(query("select to_regclass('artales_legal_private.withdrawal_notices') is null and not exists(select 1 from supabase_migrations.schema_migrations where version='"+withdrawalVersion+"')"),"t");
 assert.equal(c3Snapshot(),withdrawalPrior);
 query("drop function public.artales_admin_withdrawals(uuid,uuid,integer)");
 cli(pushArgs);
 const withdrawalRow=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+withdrawalVersion+"'"));
 assert.equal(withdrawalRow.statementCount,1);
 assertLedgerSourceMatch(withdrawalRow,withdrawalBody);
 psql(["-f","tests/db/artalesEconomicRpcC3WithdrawalVerification.sql"]);
 query("notify pgrst, 'reload schema'");
 const withdrawalArgs=["c3500000-0000-4000-8000-000000000005",null,"Synthetic","Unverified","reader@example.test","en"];
 let accepted;
 for(let i=0;i<10;i++){
  accepted=await rpc("artales_receive_withdrawal",withdrawalArgs);
  if(accepted.status<300||accepted.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(accepted.status,200,JSON.stringify(accepted.body));
 assert.equal(accepted.body.id,withdrawalArgs[0]);
 assert.deepEqual(await Promise.all([rpc("artales_receive_withdrawal",withdrawalArgs),rpc("artales_receive_withdrawal",withdrawalArgs)]),[accepted,accepted]);
 assert.ok((await rpc("artales_receive_withdrawal",withdrawalArgs,status.ANON_KEY)).status>=400);
 assert.ok((await own(first,"rpc/artales_receive_withdrawal","POST",{p_request:withdrawalArgs[0],p_actor:first.id,p_name:"Synthetic",p_contract:"Unverified",p_email:"reader@example.test",p_locale:"en"})).status>=400);
 assert.equal(query("select count(*) from artales_legal_private.withdrawal_case_links where notice_id='"+withdrawalArgs[0]+"'"),"0");
 assert.equal(c3Snapshot(),withdrawalPrior,"C3b intake changed economic state");
 console.log("PASS: atomic C3b notice intake, exact ledger, PostgREST replay, browser denial, case linkage and no economic mutation");


 // C3c: exact migration and late collision rollback, no inferred historical hold.
 const economicName="20261225193509_artales_withdrawal_economic_settlement_v1.sql",economicVersion=economicName.slice(0,14);
 const economicBody=readFileSync(join(sourceDir,economicName),"utf8"),economicPrior=c3Snapshot();
 copyFileSync(join(sourceDir,economicName),join(stageDir,economicName));
 const originalGiftDefinition=query("select pg_get_functiondef('public.artales_gift_reader_credit(uuid,integer,uuid)'::regprocedure)");
 const driftedGiftDefinition=originalGiftDefinition.replace(/\$function\$\s*declare/i,"$function$\n-- synthetic drift only\ndeclare");
 assert.notEqual(driftedGiftDefinition,originalGiftDefinition);
 query(driftedGiftDefinition);
 try {
  assert.throws(()=>cli(rejectArgs),/C3c canonical economic function drift/);
  assert.equal(query("select to_regclass('artales_legal_private.withdrawal_holds') is null"),"t");
 } finally {query(originalGiftDefinition);}
 query("create function public.artales_read_withdrawal_economics(uuid,uuid) returns jsonb language sql as 'select null::jsonb'");
 assert.throws(()=>cli(rejectArgs),/artales_read_withdrawal_economics/);
 assert.equal(query("select to_regclass('artales_legal_private.withdrawal_holds') is null and not exists(select 1 from supabase_migrations.schema_migrations where version='"+economicVersion+"')"),"t");
 assert.equal(c3Snapshot(),economicPrior);
 query("drop function public.artales_read_withdrawal_economics(uuid,uuid)");
 cli(pushArgs);
 const economicRow=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+economicVersion+"'"));
 assert.equal(economicRow.statementCount,1);
 assertLedgerSourceMatch(economicRow,economicBody);
 assert.equal(c3Snapshot(),economicPrior,"C3c migration changed existing economic state");
 psql(["-f","tests/db/artalesEconomicRpcC3WithdrawalEconomicsVerification.sql"]);
 query("notify pgrst, 'reload schema'");
 const economicCase=query("select case_id from artales_legal_private.withdrawal_case_links where notice_id='c3600000-0000-4000-8000-000000000003'");
 const economicArgs=[actor,economicCase];
 let economic;
 for(let i=0;i<10;i++){
  economic=await rpc("artales_read_withdrawal_economics",economicArgs);
  if(economic.status<300||economic.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.equal(economic.status,200,JSON.stringify(economic.body));
 assert.equal(economic.body.code,"registered");
 assert.equal(economic.body.resolution,"reverse");
 assert.ok((await rpc("artales_read_withdrawal_economics",economicArgs,status.ANON_KEY)).status>=400);
 assert.ok((await own(first,"rpc/artales_read_withdrawal_economics","POST",{p_actor:actor,p_case:economicCase})).status>=400);

 // Actual separate transactions contend for the same wallet lock. Either
 // receipt first (5 held, debit denied) or debit first (4 held, debit once).
 const raceUser="c3600000-0000-4000-8000-000000000012";
 const raceOrder=query("select id from public.orders where user_id='"+raceUser+"' and metadata->>'idempotency_key'='c3c-race'");
 const raceNotice="c3600000-0000-4000-8000-000000000014";
 const [raceReceipt,raceSpend]=await Promise.all([
  rpc("artales_receive_withdrawal",[raceNotice,raceUser,"Synthetic",raceOrder,"reader@example.test","en"]),
  rpc("artales_gift_reader_credit",[raceUser,1,"c3600000-0000-4000-8000-000000000015"])
 ]);
 assert.equal(raceReceipt.status,200,JSON.stringify(raceReceipt.body));
 assert.equal(raceSpend.status,200,JSON.stringify(raceSpend.body));
 assert.ok(["credit_gifted","not_enough_credit"].includes(raceSpend.body.code));
 const expectedHold=raceSpend.body.code==="credit_gifted"?4:5;
 const raceWallet=JSON.parse(query("select public.artales_read_wallet_totals('"+raceUser+"')"));
 assert.equal(raceWallet.at_credit_held,String(expectedHold));
 assert.equal(raceWallet.at_credit_total,String(expectedHold));
 assert.equal(raceWallet.at_credit_balance,"0");
 assert.equal(query("select count(*) from artales_legal_private.withdrawal_holds where order_id='"+raceOrder+"'"),"1");
 console.log("PASS: atomic C3c settlement, exact provider ledger, isolated reservation and revocations, browser denial, and wallet contention");


 // C4c/D1: only synthetic data and fake provider identifiers, no Resend request.
 // Production profiles already have this column; extend the disposable fixture.
 query("alter table public.profiles add column email text");
 query("update public.profiles set email='wrong@example.test' where id='"+first.id+"'");
 const mailName="20261227081500_artales_transactional_mail_v1.sql",mailVersion=mailName.slice(0,14);
 const mailBody=readFileSync(join(sourceDir,mailName),"utf8"),mailPrior=c3Snapshot();
 copyFileSync(join(sourceDir,mailName),join(stageDir,mailName));
 query("create function public.artales_admin_document_mail(uuid,integer,uuid,text) returns jsonb language sql as 'select null::jsonb'");
 assert.throws(()=>cli(rejectArgs),/artales_admin_document_mail/);
 assert.equal(query("select to_regclass('artales_legal_private.transactional_mail_attempts') is null and not exists(select 1 from supabase_migrations.schema_migrations where version='"+mailVersion+"')"),"t");
 query("drop function public.artales_admin_document_mail(uuid,integer,uuid,text)");
 cli(pushArgs);
 const mailRow=JSON.parse(query("select json_build_object('statementCount',cardinality(statements),'ledgerSha256',encode(sha256(convert_to(to_json(statements)::text,'UTF8')),'hex'),'statements',to_json(statements)) from supabase_migrations.schema_migrations where version='"+mailVersion+"'"));
 assert.equal(mailRow.statementCount,1);
 assertLedgerSourceMatch(mailRow,mailBody);
 assert.equal(c3Snapshot(),mailPrior,"mail migration mutated economic or profile rows");
 assert.equal(query("select count(*) from artales_legal_private.transactional_mail_attempts"),"0");
 assert.equal(query("select not has_table_privilege('service_role','artales_legal_private.transactional_mail_attempts','SELECT,INSERT,UPDATE,DELETE') and not has_table_privilege('authenticated','artales_legal_private.transactional_mail_sources','SELECT')"),"t");

 const ownReview=await rpc("artales_prepare_qr_contract_review",[first.id,"c4c-mail-test",c3Review.locale,c3Review.offer]);
 assert.equal(ownReview.status,200,JSON.stringify(ownReview.body));
 const mailReview=JSON.parse(query("select to_jsonb(q) from artales_legal_private.qr_reviews q where request_key='c4c-mail-test'"));
 const mailOrder=await rpc("artales_confirm_qr_contract_review",[first.id,mailReview.id,mailReview.review_digest,mailReview.offer,true,true]);
 assert.equal(mailOrder.body.code,"order_confirmed");
 const orderRef=mailOrder.body.order_id;
 const contractArgs=[orderRef,"contract_confirmation"];
 query("notify pgrst, 'reload schema'");
 let blockedMail;
 for(let i=0;i<10;i++){
  blockedMail=await rpc("artales_claim_document_mail",contractArgs);
  if(blockedMail.status<300||blockedMail.body.code!=="PGRST202")break;
  await new Promise(r=>setTimeout(r,500));
 }
 assert.deepEqual(blockedMail.body,{claimed:false},"mismatched profile contact must not dispatch");
 query("update public.profiles set email='c4a-first@example.com' where id='"+first.id+"'");
 const mailSnapshot=c3Snapshot();
 const [claimA,claimB]=await Promise.all([rpc("artales_claim_document_mail",contractArgs),rpc("artales_claim_document_mail",contractArgs)]);
 assert.equal(claimA.status,200,JSON.stringify(claimA.body));assert.equal(claimB.status,200,JSON.stringify(claimB.body));
 const winners=[claimA,claimB].filter(x=>x.body.claimed===true);
 assert.equal(winners.length,1);const claim=winners[0].body;
 const saved=await rpc("artales_read_own_qr_issued_document",[first.id,...contractArgs]);
 assert.equal(claim.sha256,saved.body.sha256);assert.equal(claim.content,saved.body.content);
 assert.equal(claim.recipient,"c4a-first@example.com");
 assert.deepEqual((await rpc("artales_claim_document_mail",[orderRef,"payment_receipt"])).body,{claimed:false},"no fabricated payment receipt");
 assert.ok((await rpc("artales_claim_document_mail",contractArgs,status.ANON_KEY)).status>=400);
 assert.ok((await own(first,"rpc/artales_claim_document_mail","POST",{p_reference:orderRef,p_kind:"contract_confirmation"})).status>=400);
 const providerId="c3700000-0000-4000-8000-000000000001";
 assert.equal((await rpc("artales_record_document_mail",[claim.attempt_id,"provider_accepted",providerId])).body,true);
 assert.equal((await rpc("artales_record_document_mail",[claim.attempt_id,"unknown",null])).body,false);
 const event=["msg_c4c_ci",providerId,"email.delivered",new Date().toISOString(),"a".repeat(64),"ARTales <notifications@artales.net>",claim.recipient,claim.subject];
 assert.equal((await rpc("artales_record_document_mail_event",event)).body,true);
 assert.equal((await rpc("artales_record_document_mail_event",event)).body,true);
 const mismatch=[...event];mismatch[4]="b".repeat(64);
 assert.equal((await rpc("artales_record_document_mail_event",mismatch)).body,false);
 assert.equal((await rpc("artales_reserve_manual_document_mail",[actor,...contractArgs,"info@artales.net",true])).body,false);
 const adminMail=await rpc("artales_admin_document_mail",[actor,1,...contractArgs]);
 assert.equal(adminMail.body[0].events.length,1);
 assert.equal(adminMail.body[0].events[0].type,"email.delivered");
 assert.equal(adminMail.body[0].can_reserve,false);
 assert.equal((await rpc("artales_admin_document_mail",[first.id,1,null,null])).body,null);
 assert.ok((await own(first,"rpc/artales_admin_document_mail","POST",{p_actor:actor,p_page:1,p_reference:null,p_kind:null})).status>=400);
 const noticeArgs=[withdrawalArgs[0],"withdrawal_acknowledgement"];
 const noticeClaim=await rpc("artales_claim_document_mail",noticeArgs);
 assert.equal(noticeClaim.body.claimed,true);
 assert.equal(noticeClaim.body.content,accepted.body.acknowledgement);
 assert.equal(noticeClaim.body.sha256,accepted.body.sha256);
 assert.equal((await rpc("artales_record_document_mail",[noticeClaim.body.attempt_id,"unknown",null])).body,true);
 assert.deepEqual((await rpc("artales_claim_document_mail",noticeArgs)).body,{claimed:false});
 assert.equal((await rpc("artales_reserve_manual_document_mail",[actor,...noticeArgs,"info@artales.net",true])).body,false);
 query("update artales_legal_private.transactional_mail_attempts set started_at=clock_timestamp()-interval '6 minutes' where id='"+noticeClaim.body.attempt_id+"'");
 assert.equal((await rpc("artales_admin_document_mail",[actor,1,...noticeArgs])).body[0].can_reserve,true);
 assert.equal((await rpc("artales_reserve_manual_document_mail",[actor,...noticeArgs,"info@artales.net",true])).body,true);
 const manualArgs=["c3500000-0000-4000-8000-000000000004","withdrawal_acknowledgement"];
 assert.equal((await rpc("artales_reserve_manual_document_mail",[first.id,...manualArgs,"info@artales.net",true])).body,false);
 assert.equal((await rpc("artales_reserve_manual_document_mail",[actor,...manualArgs,"info@artales.net",true])).body,true);
 assert.deepEqual((await rpc("artales_claim_document_mail",manualArgs)).body,{claimed:false});
 assert.equal((await rpc("artales_confirm_manual_document_mail",[actor,...manualArgs,"zoho-ci-id"])).body,true);
 assert.equal((await rpc("artales_confirm_manual_document_mail",[actor,...manualArgs,"zoho-ci-id"])).body,true);
 assert.equal((await rpc("artales_confirm_manual_document_mail",[actor,...manualArgs,"other-id"])).body,false);
 const recordedManual=await rpc("artales_admin_document_mail",[actor,1,...manualArgs]);
 assert.equal(recordedManual.body[0].external_reference,"zoho-ci-id");
 assert.equal(recordedManual.body[0].events.length,0);
 const raceMailArgs=["c3500000-0000-4000-8000-000000000002","withdrawal_acknowledgement"];
 const [automaticRace,manualRace]=await Promise.all([
  rpc("artales_claim_document_mail",raceMailArgs),
  rpc("artales_reserve_manual_document_mail",[actor,...raceMailArgs,"info@artales.net",true])
 ]);
 assert.equal(Number(automaticRace.body.claimed===true)+Number(manualRace.body===true),1);
 assert.equal(c3Snapshot(),mailSnapshot,"mail effects mutated economic data");
 const verifiedMailPayment=await rpc("artales_fulfill_verified_payment",[orderRef,"manual_qr","c4c-ci-bank",mailReview.offer.amount_cents,mailReview.offer.currency,actor]);
 assert.equal(verifiedMailPayment.body.code,"fulfilled",JSON.stringify(verifiedMailPayment.body));
 const paymentMailSnapshot=c3Snapshot();
 const paidArgs=[orderRef,"payment_receipt"];
 const paidClaim=await rpc("artales_claim_document_mail",paidArgs);
 assert.equal(paidClaim.body.claimed,true);
 const paidDoc=await rpc("artales_read_own_qr_issued_document",[first.id,...paidArgs]);
 assert.equal(paidClaim.body.content,paidDoc.body.content);
 assert.equal(paidClaim.body.sha256,paidDoc.body.sha256);
 assert.equal(c3Snapshot(),paymentMailSnapshot,"receipt mail changed payment/AT evidence");
 console.log("PASS: atomic C4c, exact provider ledger, real Auth contact, concurrent one-shot claim, exact attachment, role denial, event replay and manual fallback");

}finally{rmSync(root,{recursive:true,force:true});}

