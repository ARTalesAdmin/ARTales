import { test } from "node:test";
import assert from "node:assert/strict";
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
