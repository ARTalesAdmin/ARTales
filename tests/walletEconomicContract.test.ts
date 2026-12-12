import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { parseWalletTotals, readGrantOutcome, parseEffectiveReaderAccess } from "../lib/walletEconomicContract";
const valid = {ok:true,at_credit_balance:"1101",held_at_credit:"7",available_at_credit:"1094",member_unlock_balance:"1102",gifted_at:"3",patronage_total_at:"204",membership:null,held_member_unlocks:"0",library_access:false,membership_pause_count:"0"};
test("wallet reads require complete exact safe aggregates", () => {
  assert.deepEqual(parseWalletTotals(valid), {creditBalance:1094,ledgerCreditBalance:1101,heldCreditBalance:7,memberUnlockBalance:1102,giftedAt:3,patronageTotalAt:204,membership:null,heldMemberUnlocks:0,libraryAccess:false,membershipPauseCount:0});
  for (const bad of [null, {}, {...valid,ok:false}, {...valid,at_credit_balance:0}, {...valid,at_credit_balance:"-1"},
    {...valid,held_at_credit:"1102"}, {...valid,available_at_credit:"1101"}, {...valid,member_unlock_balance:"9007199254740992"}, {...valid,gifted_at:null}, {...valid,membership:undefined},{...valid,library_access:undefined},{...valid,membership_pause_count:"-1"}]) {
    assert.throws(() => parseWalletTotals(bad));
  }
  const m = {starts_at:"2026-12-08T00:00:00Z",expires_at:null,metadata:{plan:"basic"}};
  assert.deepEqual(parseWalletTotals({...valid,membership:m}).membership,m);
});
test("grant and review results fail closed on false, malformed or conflicting outcomes", () => {
  const id="c2400000-0000-4000-8000-000000000002";
  assert.deepEqual(readGrantOutcome({ok:true,code:"already_granted",entitlement_id:id},["granted","already_granted"],"entitlement_id"),{code:"already_granted",id});
  for (const bad of [{ok:false,code:"approved",request_id:id},{ok:true,code:"request_already_reviewed",request_id:id},{ok:true,code:"approved",request_id:"unknown"}]) {
    assert.throws(() => readGrantOutcome(bad,["approved"],"request_id"));
  }
});
test("internal grant paths are RPC-only and balances no longer sum truncated ledger reads", () => {
  const read=(path:string)=>readFileSync(path,"utf8");
  const action=read("app/member/entitlements/actions.ts");
  assert.doesNotMatch(action,/\.from\("reader_entitlement_requests"\)/);
  assert.match(action,/\.rpc\("artales_review_entitlement_request"/);
  assert.match(action,/\.rpc\("artales_request_online_read_grant"/);
  assert.doesNotMatch(action,/\.or\(/);
  const entitlements=read("lib/entitlements.ts");
  assert.match(entitlements,/\.rpc\("artales_grant_manual_online_read"/);
  assert.doesNotMatch(entitlements,/\.from\("reader_credit_ledger"\)/);
  for (const path of ["lib/readerMembership.ts","lib/readerCommerce.ts","lib/entitlements.ts"]) assert.match(read(path),/readWalletTotals\(/);
  assert.doesNotMatch(read("lib/readerMembership.ts"),/\.from\("reader_(?:credit|member_unlock)_ledger"\)/);
});

test("effective reader/media access is session-bound and fails closed on malformed flags",()=>{
 const user="c5400000-0000-4000-8000-000000000001",work="22222222-2222-4222-8222-222222222222";
 const access={ok:true,user_id:user,work_id:work,internal_access:false,direct_access:true,library_access:false};
 assert.deepEqual(parseEffectiveReaderAccess(access,user,work),{internalAccess:false,directAccess:true,libraryAccess:false});
 assert.throws(()=>parseEffectiveReaderAccess({...access,user_id:work},user,work));
 assert.throws(()=>parseEffectiveReaderAccess({...access,library_access:"true"},user,work));
 const src=readFileSync("lib/entitlements.ts","utf8");
 assert.match(src,/user\.id !== userId/);
 assert.match(src,/\.rpc\("artales_read_effective_reader_access"/);
 const reader=readFileSync("app/reader/[slug]/page.tsx","utf8"),media=readFileSync("app/api/media/image/route.ts","utf8");
 assert.match(reader,/canOpenFullReader\(profile, work\.id\)/);
 assert.match(media,/canOpenFullReader\(await getCurrentProfile\(\),id\)/);
});
