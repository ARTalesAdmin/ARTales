import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { parseWithdrawalFields,WITHDRAWAL_WEB_OPEN } from "../lib/withdrawalContract";
const id="c3500000-0000-4000-8000-000000000001";
const valid=()=>{const f=new FormData();for(const [k,v] of Object.entries({request_id:id,name:"Čtenář",contract:"Objednávka 01",email:"reader@example.test",locale:"cs"}))f.set(k,v);return f;};
test("parse a declaration even with freeform contract information, no required reason",()=>{
 assert.deepEqual(parseWithdrawalFields(valid()),{requestId:id,name:"Čtenář",contract:"Objednávka 01",email:"reader@example.test",locale:"cs"});
 for(const [k,v] of [["name","\n"],["contract",""],["email","a@b\nBcc: other@example.test"],["request_id","invalid"],["locale","de"]]){const f=valid();f.set(k,v);assert.equal(parseWithdrawalFields(f),null);}
 const f=valid();f.append("contract","duplicate");assert.equal(parseWithdrawalFields(f),null);
});
test("production gate remains closed until durable acknowledgement delivery and abuse controls",()=>{
 assert.equal(WITHDRAWAL_WEB_OPEN,false);
 const source=readFileSync("app/legal/withdrawal/actions.ts","utf8");assert.ok(source.indexOf("if (!WITHDRAWAL_WEB_OPEN)")<source.indexOf("return fields ? receiveWithdrawal"));
 assert.match(readFileSync("app/legal/withdrawal/WithdrawalForm.tsx","utf8"),/Potvrdit odstoupení od smlouvy/);
});
