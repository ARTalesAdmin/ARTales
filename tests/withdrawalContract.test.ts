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
 const source=readFileSync("app/legal/withdrawal/actions.ts","utf8");
 const gate=source.indexOf("if (!WITHDRAWAL_WEB_OPEN)"),intake=source.indexOf("const result=await receiveWithdrawal(fields)");
 const mail=source.indexOf('if(result.status==="received")await sendIssuedDocument(result.receipt.id,"withdrawal_acknowledgement")');
 assert.ok(gate>=0 && intake>gate && mail>intake,"intake and mail must remain behind the closed gate; send only after receipt");
 assert.match(readFileSync("app/legal/withdrawal/WithdrawalForm.tsx","utf8"),/Potvrdit odstoupení od smlouvy/);
});
