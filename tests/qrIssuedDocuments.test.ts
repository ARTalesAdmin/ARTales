import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { parseQrDocumentIndex, parseQrIssuedDocument, isQrDocumentKind } from "../lib/qrIssuedDocuments";
const orderId="c3100000-0000-4000-8000-000000000001";
const content="ARTales • Šťastné čtení\n";
const doc={order_id:orderId,kind:"contract_confirmation",locale:"cs",format_version:"artales-qr-document-v1",content,sha256:createHash("sha256").update(content,"utf8").digest("hex")};
test("read exact UTF-8 bytes and verify order, kind, format, digest",()=>{
 assert.equal(parseQrIssuedDocument(doc,orderId,"contract_confirmation"),content);
 for(const d of [{...doc,content:"tampered"},{...doc,format_version:"v2"},{...doc,locale:"de"},{...doc,kind:"payment_receipt"},{...doc,order_id:"wrong"}]) {
   assert.equal(parseQrIssuedDocument(d,orderId,"contract_confirmation"),null);
 }
 assert.equal(parseQrIssuedDocument(doc,"invalid","contract_confirmation"),null);
 assert.equal(isQrDocumentKind("invoice"),false);
});
test("reject malformed or duplicate index, never invent a document",()=>{
 const index=parseQrDocumentIndex([{order_id:orderId,kind:"contract_confirmation"}]);
 assert.deepEqual(index?.[orderId],["contract_confirmation"]);
 assert.equal(parseQrDocumentIndex([{order_id:orderId,kind:"contract_confirmation"},{order_id:orderId,kind:"contract_confirmation"}]),null);
 assert.equal(parseQrDocumentIndex([{order_id:"wrong",kind:"payment_receipt"}]),null);
 assert.equal(parseQrDocumentIndex([{order_id:orderId,kind:"receipt"}]),null);
});

test("QR checkout needs no customer report; admin pending queue is based on order state only",()=>{
 const page=readFileSync("app/checkout/qr/page.tsx","utf8");
 const actions=readFileSync("app/checkout/qr/actions.ts","utf8");
 assert.doesNotMatch(page+actions,/reportManualQrPayment|userReportedPaidAt|Platbu jsem odeslal|I have sent the payment/);
 assert.match(page,/Platbu nám nemusíš oznamovat/);
 assert.match(page,/You do not need to notify us about your payment/);
 const source=readFileSync("lib/manualQrAdmin.ts","utf8");
 const filter=source.split('statusFilter === "pending"')[1]?.split('} else if')[0];
 const count=source.split('export async function countPendingQrPayments(')[1];
 for (const part of [filter,count]) {
  assert.ok(part);
  assert.match(part,/\.eq\("status","pending_payment"\)\.eq\("payment_status","pending"\)/);
  assert.doesNotMatch(part,/user_reported_paid_at/);
 }
 assert.match(count,/count:"exact",head:true/);
});
