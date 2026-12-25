import { test } from "node:test";
import assert from "node:assert/strict";
import { parseWithdrawalEconomics } from "../lib/withdrawalEconomics";
const a="c3600000-0000-4000-8000-000000000001";
const b="c3600000-0000-4000-8000-000000000002";
const base={code:"registered",order_id:a,emission_id:b,issued:5,reserved_at:2,held:2,consumed_at_registration:3,available:4,resolution:null,rights:[],decisions:[]};
test("hold identity and arithmetic must be coherent",()=>{
 assert.deepEqual(parseWithdrawalEconomics(base),base);
 assert.equal(parseWithdrawalEconomics({...base,held:3}),null);
 assert.equal(parseWithdrawalEconomics({...base,consumed_at_registration:4}),null);
 assert.equal(parseWithdrawalEconomics({...base,available:-1}),null);
 assert.equal(parseWithdrawalEconomics({...base,resolution:"reverse"}),null);
 assert.ok(parseWithdrawalEconomics({...base,resolution:"reverse",held:0}));
});
test("unproven rights and unknown cases are not promoted to actions",()=>{
 assert.deepEqual(parseWithdrawalEconomics({code:"review_only",order_id:null}),{code:"review_only",order_id:null});
 assert.deepEqual(parseWithdrawalEconomics({code:"other_case",case_id:a}),{code:"other_case",case_id:a});
 assert.equal(parseWithdrawalEconomics({...base,rights:[{entitlement_id:a,funding_debit:b,funding_ledger:"bogus"}]}),null);
 assert.equal(parseWithdrawalEconomics({...base,decisions:[{id:a,kind:"unknown"}]}),null);
});

test("rights carry the exact membership period and strict enum values",()=>{
 const right={entitlement_id:a,funding_debit:b,funding_ledger:"at",entitlement_type:"membership_access",title:"Basic",is_active:true,fully_attributable:true,allowance_remaining:2,starts_at:"2026-12-25T00:00:00Z",expires_at:"2027-01-24T00:00:00Z"};
 assert.ok(parseWithdrawalEconomics({...base,rights:[right]}));
 assert.equal(parseWithdrawalEconomics({...base,rights:[{...right,starts_at:"unknown"}]}),null);
 assert.equal(parseWithdrawalEconomics({...base,rights:[{...right,expires_at:"2026-12-24T00:00:00Z"}]}),null);
 assert.equal(parseWithdrawalEconomics({...base,rights:[{...right,funding_ledger:["at"]}]}),null);
});
