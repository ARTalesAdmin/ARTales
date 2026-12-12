import {processQrEmailOrder,type QrEmailOrderPort} from "../lib/qrCommunicationEmailOrder";
import {parseQrOrderCommunication,parseQrManualReviewAck,isQrReviewReference} from "../lib/qrCommunicationAdmin";
import { verifyQrDeliveryWebhook,receiveQrDeliveryWebhook } from "../lib/qrCommunicationEmailDelivery";
import { createHmac } from "node:crypto";
import { dispatchPinnedQrEmail,type QrEmailDispatchPort } from "../lib/qrCommunicationEmailDispatch";
import { pinPreparedQrEmail,type QrEmailPinInput } from "../lib/qrCommunicationEmailPin";
import { prepareQrResendEmail,resolveQrEmailRecipient,type QrEmailPreparationPort } from "../lib/qrCommunicationEmailPreparation";
import { prepareQrDocumentEmail } from "../lib/qrCommunicationEmail";
import { parseQrDocumentPage,processQrDocumentBatch,processQrOrderDocuments,type QrDocumentBatchPort } from "../lib/qrCommunicationBatch";
import { processQrDocument,type QrDocumentWorkPort } from "../lib/qrCommunicationProcessor";
import { parseStoredQrDocument,type StoredQrDocumentFailure } from "../lib/qrCommunicationStoredDocument";
import { storedQrDocumentResponse } from "../lib/qrCommunicationDownload";
import { test } from "node:test";
import { createHash } from "node:crypto";
import { materializeQrCommunicationV1 } from "../lib/qrCommunicationMaterialization";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { hashLegalDocument } from "../lib/legalDocumentRegistry";
import { parseQrSellerAcceptance,parseQrPaymentReceipt,renderQrSellerAcceptanceV1,renderQrPaymentReceiptV1,
  qrOrderDocumentFilename } from "../lib/qrOrderDocuments";
const orderId="33333333-3333-4333-8333-333333333333";
const evidenceId="44444444-4444-4444-8444-444444444444";
const acceptanceId="55555555-5555-4555-8555-555555555555";
const receiptId="66666666-6666-4666-8666-666666666666";
const doc=(id:string,content:string)=>({id,content,sha256:hashLegalDocument(content)});
const review={
  review_id:"22222222-2222-4222-8222-222222222222",review_digest:"a".repeat(64),locale:"cs",
  prepared_at:"2026-12-10T12:00:00Z",expires_at:"2026-12-10T12:30:00Z",
  offer:{kind:"credit_topup",package_code:"credit_5",country:"CZ",rail:"cz_domestic_qr",currency:"CZK",
    amount_cents:12501,base_eur_cents:500,credit_amount:5,title:"Dobití ARTales · 5 AT"},
  merchant:{id:"ci-merchant-v1",brand:"ARTales",legalName:"CI seller one",registrationNumber:"00000000",
    street:"Test 1",postalCode:"000 00",city:"Test",countryCode:"CZ",email:"test@example.invalid",phone:"000"},
  terms:doc("ci-terms-v1:cs","# Původní podmínky\n"),consumer_rights:doc("ci-rights-v1:cs","# Původní práva\n"),
  terms_action_text:"Souhlasím s uvedenými obchodními podmínkami.",
  binding_action_text:"Objednávka zavazující k platbě",early_supply:"not_requested",
};
const evidence={ok:true,code:"order_confirmation_recorded",order_id:orderId,evidence_id:evidenceId,
  confirmed_at:"2026-12-10T12:02:00Z",terms_accepted:true,binding_action_confirmed:true,review};
const acceptance={ok:true,code:"seller_acceptance_recorded",order_id:orderId,acceptance_id:acceptanceId,
  policy_id:"ci-policy-v1",accepted_at:"2026-12-10T12:02:00.001Z",locale:"cs",
  statement_text:"ARTales přijímá vaši objednávku za potvrzených podmínek.",order_evidence:evidence};
const receipt={ok:true,code:"payment_receipt_recorded",order_id:orderId,receipt_id:receiptId,
  amount_minor:12501,currency:"CZK",verified_at:"2026-12-10T13:00:00Z",fulfilled_at:"2026-12-10T13:00:00Z",
  issued_at:"2026-12-10T13:00:00.001Z",received_at:null,verification_method:"admin_attestation",
  issued_at_credit:5,seller_acceptance:acceptance};

test("seller acceptance has distinct authority, exact language/statement and original order",()=>{
  const parsed=parseQrSellerAcceptance(acceptance,orderId);
  assert.ok(parsed.ok);
  const copy=renderQrSellerAcceptanceV1(parsed.acceptance);
  assert.equal(copy,renderQrSellerAcceptanceV1(parsed.acceptance));
  assert.ok(copy.includes(acceptanceId));
  assert.ok(copy.includes(acceptance.statement_text));
  assert.ok(copy.includes(review.terms.content));
  assert.ok(copy.includes("Sama nedokládá datum doručení zákazníkovi"));
  assert.ok(copy.includes("PŘÍLOHA: PŮVODNÍ POTVRZENÍ"));
  for(const bad of [{...acceptance,order_id:evidenceId},{...acceptance,policy_id:""},
    {...acceptance,locale:"en"},{...acceptance,statement_text:"Paid"},
    {...acceptance,accepted_at:"2026-12-10T11:00:00Z"},{...acceptance,delivered_at:receipt.issued_at},
    {...acceptance,order_evidence:{...evidence,terms_accepted:false}},
    {...acceptance,order_evidence:{...evidence,review:{...review,terms:{...review.terms,content:"changed"}}}}]){
    assert.equal(parseQrSellerAcceptance(bad,orderId).ok,false);
  }
  assert.deepEqual(parseQrSellerAcceptance({ok:false,code:"seller_acceptance_unavailable"},orderId),
    {ok:false,reason:"seller_acceptance_unavailable"});
});
test("receipt reflects exact verified amount, original seller, separate timestamps, no bank/refund fabrication",()=>{
  const parsed=parseQrPaymentReceipt(receipt,orderId);
  assert.ok(parsed.ok);
  const copy=renderQrPaymentReceiptV1(parsed.receipt);
  assert.equal(copy,renderQrPaymentReceiptV1(parsed.receipt));
  assert.ok(copy.includes(receiptId));
  assert.ok(copy.includes("125,01 CZK"));
  assert.ok(copy.includes("5 AT"));
  assert.ok(copy.includes("CI seller one"));
  assert.ok(copy.includes("Přesné datum přijetí peněz na účet není v evidenci doloženo."));
  assert.ok(copy.includes("Nejde o daňový doklad"));
  for(const bad of [{...receipt,receipt_id:"x"},{...receipt,amount_minor:12500},{...receipt,currency:"EUR"},
    {...receipt,issued_at_credit:0},{...receipt,received_at:receipt.verified_at},
    {...receipt,verification_method:"bank_api"},{...receipt,verified_at:acceptance.accepted_at},
    {...receipt,issued_at:"2026-12-10T12:00:00Z"},{...receipt,refunded_at:receipt.issued_at},
    {...receipt,provider_payment_id:"private"},{...receipt,seller_acceptance:{...acceptance,policy_id:""}}]){
    assert.equal(parseQrPaymentReceipt(bad,orderId).ok,false);
  }
  assert.deepEqual(parseQrPaymentReceipt({ok:false,code:"payment_receipt_unavailable"},orderId),
    {ok:false,reason:"payment_receipt_unavailable"});
  assert.equal(qrOrderDocumentFilename(orderId,"payment-receipt"),"ARTales-order-"+orderId+"-payment-receipt-v1.txt");
  assert.throws(()=>qrOrderDocumentFilename("bad\n","payment-receipt"),/Invalid/);
});
test("English support payment has no credited AT and preserves exact original evidence",()=>{
  const en={...review,locale:"en",offer:{...review.offer,kind:"support",package_code:"support_5",country:"DE",
    rail:"sepa_qr",currency:"EUR",amount_cents:500,credit_amount:null,title:"ARTales support"},
    terms:doc("ci-terms-v1:en","Original terms"),consumer_rights:doc("ci-rights-v1:en","Original rights"),
    terms_action_text:"I agree to the stated terms of sale.",binding_action_text:"Order with obligation to pay"};
  const a={...acceptance,locale:"en",statement_text:"ARTales accepts your order on the confirmed terms.",
    order_evidence:{...evidence,review:en}};
  const r=parseQrPaymentReceipt({...receipt,amount_minor:500,currency:"EUR",issued_at_credit:0,seller_acceptance:a},orderId);
  assert.ok(r.ok);
  const copy=renderQrPaymentReceiptV1(r.receipt);
  assert.ok(copy.includes("5.00 EUR"));
  assert.ok(copy.includes("One-time voluntary support with no AT issuance."));
  assert.ok(!copy.includes("Originally issued credits"));
  assert.equal(parseQrPaymentReceipt({...receipt,amount_minor:500,currency:"EUR",issued_at_credit:5,seller_acceptance:a},orderId).ok,false);
});
test("read-only private download, server-derived owner and allowlisted document types",()=>{
  const read=(path:string)=>readFileSync(new URL("../"+path,import.meta.url),"utf8");
  const server=read("lib/qrOrderDocumentsServer.ts");
  assert.match(server,/import "server-only"/);
  assert.match(server,/const actor=await getCurrentProfile\(\)/);
  assert.ok(server.indexOf("if(!isActiveProfile(actor))")<server.indexOf("createAdminClient()"));
  assert.match(server,/p_user_id:actor\.id,p_order_id:canonicalOrderId/);
  assert.match(server,/readOwnQrDocument\(orderId,"artales_read_own_qr_seller_acceptance"\)/);
  assert.match(server,/readOwnQrDocument\(orderId,"artales_read_own_qr_payment_receipt"\)/);
  assert.doesNotMatch(server,/\.from\(|\.(insert|update|delete|upsert)\(/);
  const route=read("app/api/payments/qr/[orderId]/documents/[kind]/route.ts");
  const response=read("lib/qrCommunicationDownload.ts");
  assert.match(response,/"Cache-Control":"private, no-store, max-age=0"/);
  assert.match(response,/"Content-Disposition":'attachment;/);
  assert.match(route,/if\(kind!=="seller-acceptance"&&kind!=="payment-receipt"\)/);
  assert.match(route,/await readOwnStoredQrDocument\(orderId,kind\)/);
  assert.doesNotMatch(route,/renderQr|readQrSellerAcceptance|readQrPaymentReceipt/);
  assert.doesNotMatch(route,/createAdminClient\(|export async function (POST|PUT|PATCH|DELETE)/);
  const page=read("app/checkout/qr/page.tsx");
  assert.match(page,/readOwnStoredQrDocument\(order\.id,"seller-acceptance"\)/);
  assert.match(page,/readOwnStoredQrDocument\(order\.id,"payment-receipt"\)/);
  assert.match(page,/\{sellerAcceptance\.ok \? <>/);
  assert.match(page,/\{paymentReceipt\.ok \? <>/);
  assert.match(page,/sellerAcceptance\.reason==="document_queued"/);
  assert.match(page,/paymentReceipt\.reason==="document_queued"/);
  assert.doesNotMatch(page,/readQrSellerAcceptance|readQrPaymentReceipt|renderQrSellerAcceptance|renderQrPaymentReceipt/);
});

test("queued confirmation materialization uses exact UTF-8 source and frozen V1 copies, not regenerated JSON",()=>{
  const expected={queueId:"77777777-7777-4777-8777-777777777777",orderId,recipientUserId:"88888888-8888-4888-8888-888888888888"};
  const row=(raw:unknown,paid:boolean,locale:"cs"|"en"="cs")=>{
    const bytes=Buffer.from(JSON.stringify(raw,null,2)+"\n","utf8");
    return {id:expected.queueId,order_id:expected.orderId,recipient_user_id:expected.recipientUserId,
      kind:paid?"verified_payment":"seller_acceptance",acceptance_id:acceptanceId,receipt_id:paid?receiptId:null,locale,
      source_format:"artales-qr-communication-source-v1",
      document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
      source_utf8_hex:bytes.toString("hex"),source_sha256:createHash("sha256").update(bytes).digest("hex"),
      queued_at:"2026-12-10T13:00:00.002000+00:00"};
  };
  const enReview={...review,locale:"en",offer:{...review.offer,kind:"support",package_code:"support_5",country:"DE",
    rail:"sepa_qr",currency:"EUR",amount_cents:500,credit_amount:null,title:"ARTales support"},
    terms:doc("ci-terms-v1:en","Original terms"),consumer_rights:doc("ci-rights-v1:en","Original rights"),
    terms_action_text:"I agree to the stated terms of sale.",binding_action_text:"Order with obligation to pay"};
  const enAcceptance={...acceptance,locale:"en",statement_text:"ARTales accepts your order on the confirmed terms.",
    order_evidence:{...evidence,review:enReview}};
  const enReceipt={...receipt,amount_minor:500,currency:"EUR",issued_at_credit:0,seller_acceptance:enAcceptance};
  for(const [a,r,locale] of [[acceptance,receipt,"cs"],[enAcceptance,enReceipt,"en"]] as const){
    const pa=parseQrSellerAcceptance(a,orderId),pr=parseQrPaymentReceipt(r,orderId);
    assert.ok(pa.ok);assert.ok(pr.ok);
    for(const [raw,paid,text] of [[a,false,renderQrSellerAcceptanceV1(pa.acceptance)],
      [r,true,renderQrPaymentReceiptV1(pr.receipt)]] as const){
      const q=row(raw,paid,locale);
      const m=materializeQrCommunicationV1(q,expected);
      assert.ok(m.ok);
      assert.equal(m.document.contentUtf8Hex,Buffer.from(text,"utf8").toString("hex"));
      assert.equal(m.document.documentSha256,hashLegalDocument(text));
      assert.equal(m.document.sourceSha256,q.source_sha256);
      assert.notEqual(m.document.sourceSha256,m.document.documentSha256);
      assert.equal(m.document.filename,qrOrderDocumentFilename(orderId,paid?"payment-receipt":"seller-acceptance"));
      assert.equal(m.document.contentType,"text/plain; charset=utf-8");
      assert.equal(m.document.recipientUserId,expected.recipientUserId);
      assert.equal(m.document.receiptId,paid?receiptId:null);
      assert.equal(Object.isFrozen(m.document),true);
      assert.deepEqual(materializeQrCommunicationV1(q,expected),m);
      assert.ok(!("deliveredAt" in m.document)&&!("dispatchedAt" in m.document)&&!("availableAt" in m.document));
    }
  }
  const q=row(receipt,true);
  for(const bad of [{...q,id:orderId},{...q,order_id:evidenceId},{...q,recipient_user_id:orderId},
    {...q,receipt_id:evidenceId},{...q,acceptance_id:evidenceId},{...q,locale:"en"},
    {...q,source_format:"future"},{...q,document_format:"artales-qr-seller-acceptance-v1"},
    {...q,source_sha256:"0".repeat(64)},{...q,source_utf8_hex:q.source_utf8_hex+"00"},
    {...q,source_utf8_hex:"a"},{...q,queued_at:"2026-12-10T12:00:00Z"},
    {...q,delivery_at:receipt.issued_at},row({...receipt,amount_minor:1},true),
    row({...receipt,seller_acceptance:{...acceptance,order_evidence:{...evidence,review:{...review,
      terms:{...review.terms,content:"tampered"}}}}},true),
    {...q,source_utf8_hex:"ff",source_sha256:createHash("sha256").update(Buffer.from("ff","hex")).digest("hex")}])
    assert.deepEqual(materializeQrCommunicationV1(bad,expected),{ok:false,reason:"invalid_queue_source"});
  assert.equal(materializeQrCommunicationV1(q,{...expected,recipientUserId:orderId}).ok,false);
  const compact=Buffer.from(JSON.stringify(receipt),"utf8");
  const reformatted={...q,source_utf8_hex:compact.toString("hex"),source_sha256:createHash("sha256").update(compact).digest("hex")};
  const before=materializeQrCommunicationV1(q,expected),after=materializeQrCommunicationV1(reformatted,expected);
  assert.ok(before.ok);assert.ok(after.ok);
  assert.notEqual(before.document.sourceSha256,after.document.sourceSha256);
  assert.equal(before.document.documentSha256,after.document.documentSha256);
});

test("stored documents are read byte-for-byte, never inferred or regenerated",()=>{
  const queueId="77777777-7777-4777-8777-777777777777";
  for(const kind of ["seller-acceptance","payment-receipt"] as const){
    const paid=kind==="payment-receipt";
    const original=paid?"Verified original receipt\r\n\n":"Původní potvrzení: čtenář · ARTales\r\n\n";
    const bytes=Buffer.from(original,"utf8");
    const row={ok:true,code:"document_materialized",queue_id:queueId,order_id:orderId,
      kind:paid?"verified_payment":"seller_acceptance",locale:paid?"en":"cs",
      source_sha256:"a".repeat(64),document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
      document_sha256:createHash("sha256").update(bytes).digest("hex"),
      content_utf8_hex:bytes.toString("hex"),content_type:"text/plain; charset=utf-8",
      materialized_at:"2026-12-11T08:30:01.123456+00:00"};
    const parsed=parseStoredQrDocument(row,orderId,kind);
    assert.ok(parsed.ok);
    assert.equal(parsed.document.contentUtf8Hex,row.content_utf8_hex);
    assert.equal(Buffer.from(parsed.document.contentUtf8Hex,"hex").toString("utf8"),original);
    assert.equal(parsed.document.documentSha256,row.document_sha256);
    assert.equal(parsed.document.sourceSha256,row.source_sha256);
    assert.equal(parsed.document.materializedAt,row.materialized_at);
    assert.equal(parsed.document.filename,qrOrderDocumentFilename(orderId,kind));
    assert.equal(Object.isFrozen(parsed.document),true);
    assert.deepEqual(parseStoredQrDocument(row,orderId,kind),parsed);
    assert.ok(!("deliveredAt" in parsed.document)&&!("availableAt" in parsed.document));
    for(const bad of [{...row,order_id:evidenceId},{...row,queue_id:"invalid"},{...row,locale:"de"},
      {...row,kind:paid?"seller_acceptance":"verified_payment"},{...row,document_format:"unknown-v2"},
      {...row,source_sha256:"bad"},{...row,document_sha256:"0".repeat(64)},
      {...row,content_utf8_hex:row.content_utf8_hex+"00"},{...row,content_utf8_hex:"a"},
      {...row,content_type:"text/html"},{...row,materialized_at:"2026-12-11"},
      {...row,delivered_at:row.materialized_at},{...row,recipient_user_id:evidenceId},
      {...row,content_utf8_hex:"ff",document_sha256:createHash("sha256").update(Buffer.from("ff","hex")).digest("hex")},
      {...row,content_utf8_hex:"00",document_sha256:createHash("sha256").update(Buffer.from("00","hex")).digest("hex")}])
      assert.deepEqual(parseStoredQrDocument(bad,orderId,kind),{ok:false,reason:"unknown_result"});
    assert.equal(parseStoredQrDocument(row,evidenceId,kind).ok,false);
    for(const code of ["order_not_found","communication_source_unavailable","document_queued"] as const){
      assert.deepEqual(parseStoredQrDocument({ok:false,code},orderId,kind),{ok:false,reason:code});
    }
    assert.deepEqual(parseStoredQrDocument({ok:false,code:"document_queued",delivered_at:"now"},orderId,kind),
      {ok:false,reason:"unknown_result"});
  }
});
test("stored document adapter is owner-scoped and read-only; route has no write or render fallback",()=>{
  const source=readFileSync(new URL("../lib/qrCommunicationStoredDocumentServer.ts",import.meta.url),"utf8");
  assert.match(source,/import "server-only"/);
  assert.match(source,/const actor=await getCurrentProfile\(\)/);
  assert.ok(source.indexOf("if(!isActiveProfile(actor))")<source.indexOf("createAdminClient()"));
  assert.match(source,/\.rpc\("artales_read_own_qr_communication_document"/);
  assert.match(source,/p_user_id:actor\.id,p_order_id:canonicalOrderId,p_kind:dbKind/);
  assert.doesNotMatch(source,/\.(insert|update|upsert|delete)\(/);
  const route=readFileSync(new URL("../app/api/payments/qr/[orderId]/documents/[kind]/route.ts",import.meta.url),"utf8");
  assert.match(route,/readOwnStoredQrDocument/);
  assert.doesNotMatch(route,/processQrDocument|processPending|renderQr|\.rpc\(/);
});

test("internal document processor binds actual V1 bytes to queue and verifies committed acknowledgement",async()=>{
  const item={queueId:"77777777-7777-4777-8777-777777777777",orderId,recipientUserId:"88888888-8888-4888-8888-888888888888"};
  for(const [raw,paid] of [[acceptance,false],[receipt,true]] as const){
    const bytes=Buffer.from(JSON.stringify(raw)+"\n","utf8");
    const source={id:item.queueId,order_id:item.orderId,recipient_user_id:item.recipientUserId,
      kind:paid?"verified_payment":"seller_acceptance",acceptance_id:acceptanceId,receipt_id:paid?receiptId:null,locale:"cs",
      source_format:"artales-qr-communication-source-v1",
      document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
      source_utf8_hex:bytes.toString("hex"),source_sha256:createHash("sha256").update(bytes).digest("hex"),
      queued_at:"2026-12-10T13:00:00.002000+00:00"};
    const m=materializeQrCommunicationV1(source,item);assert.ok(m.ok);
    const d=m.document;
    const expectedInput={p_queue_id:item.queueId,p_order_id:item.orderId,p_recipient_user_id:item.recipientUserId,
      p_source_sha256:source.source_sha256,p_document_format:source.document_format,
      p_content_utf8_hex:d.contentUtf8Hex,p_document_sha256:d.documentSha256};
    const ack={ok:true,code:"document_materialized",queue_id:item.queueId,order_id:item.orderId,
      source_sha256:source.source_sha256,document_format:source.document_format,document_sha256:d.documentSha256,
      materialized_at:"2026-12-10T13:00:01.123456+00:00"};
    let calls=0;
    const port:QrDocumentWorkPort={
      async read(id){assert.equal(id,item.queueId);return source;},
      async store(input){calls++;assert.deepEqual(input,expectedInput);return ack;},
    };
    const success={ok:true,queueId:item.queueId,orderId:item.orderId,documentSha256:d.documentSha256,
      materializedAt:ack.materialized_at};
    assert.deepEqual(await processQrDocument(item,port),success);
    assert.deepEqual(await processQrDocument(item,port),success);
    assert.equal(calls,2);
    assert.deepEqual(await processQrDocument({...item,recipientUserId:orderId},port),{ok:false,reason:"invalid_queue_source"});
    assert.deepEqual(await processQrDocument({...item,queueId:"invalid"},port),{ok:false,reason:"invalid_work_item"});
    assert.deepEqual(await processQrDocument(item,{...port,async read(){return null;}}),{ok:false,reason:"source_unavailable"});
    assert.deepEqual(await processQrDocument(item,{...port,async read(){return {...source,source_sha256:"0".repeat(64)};}}),
      {ok:false,reason:"invalid_queue_source"});
    assert.equal(calls,2);
    for(const bad of [{...ack,order_id:evidenceId},{...ack,queue_id:evidenceId},
      {...ack,document_sha256:"0".repeat(64)},{...ack,source_sha256:"0".repeat(64)},
      {...ack,document_format:"unknown"},{...ack,materialized_at:"2026-12-10T12:00:00Z"},
      {...ack,delivered_at:ack.materialized_at},null]){
      assert.deepEqual(await processQrDocument(item,{...port,async store(){return bad;}}),{ok:false,reason:"unknown_result"});
    }
    for(const code of ["source_mismatch","invalid_document","document_conflict"] as const){
      assert.deepEqual(await processQrDocument(item,{...port,async store(){return {ok:false,code};}}),{ok:false,reason:code});
    }
    assert.deepEqual(await processQrDocument(item,{...port,async store(input){
      await port.store(input);throw new Error("Synthetic lost acknowledgement");
    }}),{ok:false,reason:"unknown_result"});
    assert.deepEqual(await processQrDocument(item,port),success);
    assert.deepEqual(await processQrDocument(item,{...port,async read(){throw new Error("Synthetic read failure");}}),
      {ok:false,reason:"unknown_result"});
  }
});
test("document processor server port uses only the existing source and store RPCs",()=>{
  const source=readFileSync(new URL("../lib/qrCommunicationProcessorServer.ts",import.meta.url),"utf8");
  assert.match(source,/import "server-only"/);
  assert.match(source,/processQrDocument\(item,/);
  assert.deepEqual([...source.matchAll(/\.rpc\("([^"]+)"/g)].map(m=>m[1]),
    ["artales_read_qr_communication_source","artales_store_qr_communication_document"]);
  assert.doesNotMatch(source,/use server|setInterval|setTimeout|\.(insert|update|upsert|delete)\(/);
});

test("pending document pages preserve microseconds and reject invalid identity, bounds and ordering",()=>{
  const a={queue_id:"77777777-7777-4777-8777-777777777777",order_id:orderId,
    recipient_user_id:"88888888-8888-4888-8888-888888888888",queued_at:"2026-12-10T13:00:00.002001Z"};
  const b={...a,queue_id:"77777777-7777-4777-8777-777777777778",queued_at:"2026-12-10T13:00:00.002002Z"};
  const page={ok:true,items:[a,b],has_more:true};
  const parsed=parseQrDocumentPage(page,2,null);
  assert.ok(parsed);
  assert.deepEqual(parsed.next,{queueId:b.queue_id,queuedAt:b.queued_at});
  assert.equal(parsed.items.length,2);
  assert.equal(parseQrDocumentPage(page,2,{queueId:a.queue_id,queuedAt:a.queued_at}),null);
  for(const bad of [{...page,items:[b,a]},{...page,items:[a,a]},{...page,items:[a]},
    {...page,items:[{...a,queued_at:"2026-02-30T13:00:00.000000Z"},b]},
    {...page,items:[{...a,queued_at:"2026-12-10T13:00:00.002Z"},b]},
    {...page,items:[{...a,recipient_user_id:"bad"},b]},
    {...page,items:[{...a,email:"synthetic"},b]},{...page,has_more:"true"}])
    assert.equal(parseQrDocumentPage(bad,2,null),null);
  assert.equal(parseQrDocumentPage(page,51,null),null);
  assert.equal(parseQrDocumentPage(page,1,null),null);
  assert.deepEqual(parseQrDocumentPage({ok:true,items:[],has_more:false},2,parsed.next),{items:[],next:null});
});
test("bounded batch continues past a bad source without writing it, then advances the sweep",async()=>{
  const recipient="88888888-8888-4888-8888-888888888888";
  const a={queue_id:"77777777-7777-4777-8777-777777777777",order_id:orderId,
    recipient_user_id:recipient,queued_at:"2026-12-10T13:00:00.002001Z"};
  const b={...a,queue_id:"77777777-7777-4777-8777-777777777778",queued_at:"2026-12-10T13:00:00.002002Z"};
  const bytes=Buffer.from(JSON.stringify(receipt),"utf8");
  const source={id:b.queue_id,order_id:orderId,recipient_user_id:recipient,
    kind:"verified_payment",acceptance_id:acceptanceId,receipt_id:receiptId,locale:"cs",
    source_format:"artales-qr-communication-source-v1",document_format:"artales-qr-payment-receipt-v1",
    source_utf8_hex:bytes.toString("hex"),source_sha256:createHash("sha256").update(bytes).digest("hex"),
    queued_at:b.queued_at};
  let lists=0;const reads:string[]=[];let writes=0;
  const port:QrDocumentBatchPort={
    async list(limit,after){lists++;assert.equal(limit,2);assert.equal(after,null);return {ok:true,items:[a,b],has_more:true};},
    async read(id){reads.push(id);return id===a.queue_id?null:source;},
    async store(input){writes++;assert.equal(input.p_queue_id,b.queue_id);return {
      ok:true,code:"document_materialized",queue_id:input.p_queue_id,order_id:input.p_order_id,
      source_sha256:input.p_source_sha256,document_format:input.p_document_format,
      document_sha256:input.p_document_sha256,materialized_at:"2026-12-10T13:00:01.123456Z"};
    },
  };
  const result=await processQrDocumentBatch(2,null,port);
  assert.ok(result.ok);assert.equal(result.attempted,2);assert.equal(result.materialized,1);assert.equal(result.unconfirmed,1);
  assert.deepEqual(result.results[0],{queueId:a.queue_id,outcome:{ok:false,reason:"source_unavailable"}});
  assert.equal(result.results[1].outcome.ok,true);
  assert.deepEqual(result.next,{queueId:b.queue_id,queuedAt:b.queued_at});
  assert.deepEqual(reads,[a.queue_id,b.queue_id]);assert.equal(writes,1);assert.equal(lists,1);
  assert.deepEqual(await processQrDocumentBatch(0,null,port),{ok:false,reason:"invalid_request"});
  assert.deepEqual(await processQrDocumentBatch(2,null,{...port,async list(){return {ok:true,items:[a,a],has_more:false};}}),
    {ok:false,reason:"discovery_unavailable"});
  assert.deepEqual(await processQrDocumentBatch(2,result.next,{...port,async list(limit,after){
    assert.equal(limit,2);assert.deepEqual(after,result.next);return {ok:true,items:[],has_more:false};
  }}),{ok:true,attempted:0,materialized:0,unconfirmed:0,next:null,results:[]});
  assert.equal(writes,1);
});

test("stored document HTTP download preserves exact original bytes and denies unavailable documents",async()=>{
  for(const kind of ["seller-acceptance","payment-receipt"] as const){
    const paid=kind==="payment-receipt";
    const original=Buffer.from(paid?"Original receipt\r\n\n":"Původní potvrzení · ARTales\r\n\n","utf8");
    const row={ok:true,code:"document_materialized",queue_id:"77777777-7777-4777-8777-777777777777",order_id:orderId,
      kind:paid?"verified_payment":"seller_acceptance",locale:paid?"en":"cs",source_sha256:"a".repeat(64),
      document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
      document_sha256:createHash("sha256").update(original).digest("hex"),content_utf8_hex:original.toString("hex"),
      materialized_at:"2026-12-11T08:30:01.123456+00:00",content_type:"text/plain; charset=utf-8"};
    const parsed=parseStoredQrDocument(row,orderId,kind);
    assert.ok(parsed.ok);
    const response=storedQrDocumentResponse(parsed);
    assert.equal(response.status,200);
    assert.equal(response.headers.get("content-disposition"),'attachment; filename="'+qrOrderDocumentFilename(orderId,kind)+'"');
    assert.equal(response.headers.get("content-type"),"text/plain; charset=utf-8");
    assert.equal(response.headers.get("cache-control"),"private, no-store, max-age=0");
    assert.equal(response.headers.get("x-content-type-options"),"nosniff");
    assert.deepEqual(Buffer.from(await response.arrayBuffer()),original);
    const corrupt=storedQrDocumentResponse(parseStoredQrDocument({...row,content_utf8_hex:"61"},orderId,kind));
    assert.equal(corrupt.status,503);
    assert.equal(corrupt.headers.get("content-disposition"),null);
  }
  const failures:readonly [StoredQrDocumentFailure["reason"],number][]=[
    ["not_authenticated",401],["inactive_account",403],["order_not_found",404],
    ["communication_source_unavailable",404],["document_queued",409],["unknown_result",503],
  ];
  for(const [reason,status] of failures){
    const response=storedQrDocumentResponse({ok:false,reason});
    assert.equal(response.status,status);
    assert.equal(response.headers.get("content-disposition"),null);
    assert.equal(response.headers.get("cache-control"),"private, no-store, max-age=0");
    assert.equal(response.headers.get("x-robots-tag"),"noindex, nofollow");
  }
});

test("order document processing is bounded and fails before reading unrelated work",async()=>{
  const a={queue_id:"77777777-7777-4777-8777-777777777777",order_id:orderId,
    recipient_user_id:"88888888-8888-4888-8888-888888888888",queued_at:"2026-12-10T13:00:00.002001Z"};
  const b={...a,queue_id:"77777777-7777-4777-8777-777777777778",queued_at:"2026-12-10T13:00:00.002002Z"};
  let reads=0,writes=0,lists=0;
  const port:QrDocumentBatchPort={
    async list(limit,after){lists++;assert.equal(limit,2);assert.equal(after,null);return {ok:true,has_more:false,items:[a,b]};},
    async read(){reads++;return null;},
    async store(){writes++;return null;},
  };
  const result=await processQrOrderDocuments(orderId,port);
  assert.ok(result.ok);assert.equal(result.attempted,2);assert.equal(result.unconfirmed,2);
  assert.equal(result.materialized,0);assert.equal(result.next,null);assert.equal(reads,2);assert.equal(writes,0);
  assert.deepEqual(await processQrOrderDocuments("bad",port),{ok:false,reason:"invalid_request"});
  assert.equal(lists,1);
  for(const raw of [{ok:true,has_more:false,items:[a,{...b,order_id:evidenceId}]},
    {ok:true,has_more:false,items:[a,{...b,recipient_user_id:evidenceId}]},
    {ok:true,has_more:true,items:[a,b]},{ok:false,code:"order_not_found"}]){
    assert.deepEqual(await processQrOrderDocuments(orderId,{...port,async list(){return raw;}}),
      {ok:false,reason:"discovery_unavailable"});
  }
  assert.equal(reads,2);assert.equal(writes,0);
  assert.deepEqual(await processQrOrderDocuments(orderId,{...port,async list(){return {ok:true,has_more:false,items:[]};}}),
    {ok:true,attempted:0,materialized:0,unconfirmed:0,next:null,results:[]});
});

test("post-commit processing does not replace payment success or expose a public worker",()=>{
  const read=(path:string)=>readFileSync(new URL("../"+path,import.meta.url),"utf8");
  const checkout=read("lib/qrContractCheckoutServer.ts");
  const confirm=checkout.split("export async function confirmQrContractReview(")[1];
  assert.ok(confirm);
  assert.match(confirm,/if\(read\.reviewDigest!==input\.reviewDigest\)return/);
  assert.match(confirm,/await processPendingQrDocumentsForOrder\(actor\.id,read\.orderId\);\s*return read;/);
  assert.match(confirm,/const result=parseQrConfirmationOutcome\(data\);\s*if\(result\.ok\)await processPendingQrDocumentsForOrder\(actor\.id,result\.orderId\);\s*return result;/);
  assert.doesNotMatch(checkout.split("export async function confirmQrContractReview(")[0],/await processPendingQrDocumentsForOrder/);
  const admin=read("app/member/admin/payments/actions.ts");
  const fulfill=admin.split("export async function fulfillManualQrPaymentAction(")[1].split("export async function ")[0];
  assert.ok(fulfill.indexOf("if (!result.ok)")<fulfill.indexOf("await processPendingQrDocumentsForOrder"));
  assert.match(fulfill,/success=fulfilled/);
  const retry=admin.split("export async function retryQrOrderDocumentsAction(")[1];
  assert.match(retry,/const profile=await requireAdmin\(\)/);
  assert.match(retry,/await processPendingQrDocumentsForOrder\(profile\.id,orderId\)/);
  assert.doesNotMatch(retry,/fulfillManualQrOrder|openManualQrCorrection|cancelManualQrOrderAsAdmin/);
  const server=read("lib/qrCommunicationBatchServer.ts");
  assert.match(server,/import "server-only"/);
  assert.match(server,/artales_list_pending_qr_documents_for_order/);
  assert.doesNotMatch(server,/use server|setInterval|setTimeout/);
  assert.doesNotMatch(read("app/checkout/qr/page.tsx"),/processPendingQrDocumentsForOrder/);
  assert.doesNotMatch(read("app/api/payments/qr/[orderId]/documents/[kind]/route.ts"),/processPendingQrDocumentsForOrder/);
});

test("stored document printable view uses the original verified Unicode content, not executable markup",async()=>{
  for(const kind of ["seller-acceptance","payment-receipt"] as const){
    const paid=kind==="payment-receipt";
    const original=Buffer.from("Příliš žluťoučký kůň úpěl ďábelské ódy.\n<"+"/div><script>alert(1)</script> & \"citace\"\n","utf8");
    const row={ok:true,code:"document_materialized",queue_id:"77777777-7777-4777-8777-777777777777",order_id:orderId,
      kind:paid?"verified_payment":"seller_acceptance",locale:paid?"en":"cs",source_sha256:"a".repeat(64),
      document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
      document_sha256:createHash("sha256").update(original).digest("hex"),content_utf8_hex:original.toString("hex"),
      materialized_at:"2026-12-11T08:30:01.123456+00:00",content_type:"text/plain; charset=utf-8"};
    const parsed=parseStoredQrDocument(row,orderId,kind);
    assert.ok(parsed.ok);
    const response=storedQrDocumentResponse(parsed,"print");
    const html=await response.text();
    assert.equal(response.status,200);
    assert.equal(response.headers.get("content-type"),"text/html; charset=utf-8");
    assert.equal(response.headers.get("cache-control"),"private, no-store, max-age=0");
    assert.equal(response.headers.get("content-disposition"),null);
    assert.equal(response.headers.get("x-content-type-options"),"nosniff");
    assert.equal(response.headers.get("x-frame-options"),"DENY");
    assert.match(response.headers.get("content-security-policy")??"",/default-src 'none'/);
    assert.match(response.headers.get("content-security-policy")??"",/frame-ancestors 'none'/);
    assert.match(html,/Příliš žluťoučký kůň úpěl ďábelské ódy\./);
    assert.match(html,/&lt;\/div&gt;&lt;script&gt;alert\(1\)&lt;\/script&gt; &amp; &quot;citace&quot;/);
    assert.doesNotMatch(html,/<script[ >]|<iframe[ >]/i);
    assert.ok(html.includes(row.document_sha256));
    assert.ok(html.includes(paid?'lang="en"':'lang="cs"'));
    assert.ok(html.includes(paid?"SHA-256 of original TXT (not PDF)":"SHA-256 původního TXT (nikoli PDF)"));
    assert.match(html,/@media print/);
    assert.match(html,/white-space: pre-wrap/);
    assert.deepEqual(Buffer.from(await storedQrDocumentResponse(parsed).arrayBuffer()),original);
  }
  for(const [reason,status] of [["not_authenticated",401],["inactive_account",403],["order_not_found",404],
    ["communication_source_unavailable",404],["document_queued",409],["unknown_result",503]] as const){
    const response=storedQrDocumentResponse({ok:false,reason},"print");
    assert.equal(response.status,status);
    assert.equal(response.headers.get("content-type"),"text/plain; charset=utf-8");
    assert.equal(response.headers.get("content-disposition"),null);
    assert.doesNotMatch(await response.text(),/<html/);
  }
  const route=readFileSync(new URL("../app/api/payments/qr/[orderId]/documents/[kind]/route.ts",import.meta.url),"utf8");
  assert.match(route,/searchParams\.getAll\("format"\)/);
  assert.match(route,/formats\.length>1/);
  assert.match(route,/await readOwnStoredQrDocument\(orderId,kind\)/);
  const page=readFileSync(new URL("../app/checkout/qr/page.tsx",import.meta.url),"utf8");
  assert.match(page,/documents\/seller-acceptance\?format=print/);
  assert.match(page,/documents\/payment-receipt\?format=print/);
  assert.match(page,/target="_blank" rel="noopener noreferrer"/);
});

test("email intent prepares only the exact stored attachment, without a destination or delivery assertion",()=>{
  const expected={queueId:"77777777-7777-4777-8777-777777777777",orderId,recipientUserId:"88888888-8888-4888-8888-888888888888"};
  for(const kind of ["seller-acceptance","payment-receipt"] as const){
    const paid=kind==="payment-receipt",bytes=Buffer.from("Původní potvrzení · ARTales\r\n\n","utf8");
    const document={ok:true,code:"document_materialized",queue_id:expected.queueId,order_id:orderId,
      kind:paid?"verified_payment":"seller_acceptance",locale:paid?"en":"cs",source_sha256:"a".repeat(64),
      document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
      document_sha256:createHash("sha256").update(bytes).digest("hex"),content_utf8_hex:bytes.toString("hex"),
      materialized_at:"2026-12-11T08:30:01.123456+00:00",content_type:"text/plain; charset=utf-8"};
    const row={ok:true,code:"email_job_awaiting_recipient",queue_id:expected.queueId,order_id:orderId,
      recipient_user_id:expected.recipientUserId,template_version:"artales-qr-document-email-v1",
      queued_at:document.materialized_at,document};
    const parsed=prepareQrDocumentEmail(row,expected);assert.ok(parsed.ok);
    assert.deepEqual(Buffer.from(parsed.draft.attachment.contentBase64,"base64"),bytes);
    assert.equal(parsed.draft.documentSha256,document.document_sha256);
    assert.equal(parsed.draft.attachment.filename,qrOrderDocumentFilename(orderId,kind));
    assert.equal(parsed.draft.recipientUserId,expected.recipientUserId);
    assert.equal(parsed.draft.locale,document.locale);
    assert.match(parsed.draft.subject,/ARTales/);
    assert.ok(parsed.draft.text.includes(orderId));
    assert.ok(Object.isFrozen(parsed.draft)&&Object.isFrozen(parsed.draft.attachment));
    assert.deepEqual(prepareQrDocumentEmail(row,expected),parsed);
    assert.ok(!("to" in parsed.draft)&&!("deliveredAt" in parsed.draft)&&!("providerMessageId" in parsed.draft));
    for(const bad of [{...row,recipient_user_id:orderId},{...row,queue_id:evidenceId},{...row,order_id:evidenceId},
      {...row,template_version:"future"},{...row,queued_at:"2026-12-12T08:00:00Z"},
      {...row,to:"other@example.invalid"},{...row,delivered_at:row.queued_at},
      {...row,document:{...document,content_utf8_hex:"61"}},
      {...row,document:{...document,queue_id:evidenceId}}])
      assert.deepEqual(prepareQrDocumentEmail(bad,expected),{ok:false,reason:"invalid_email_job"});
  }
});

test("Resend preparation resolves only the verified account contact and preserves exact localized attachment",async()=>{
  const expected={queueId:"77777777-7777-4777-8777-777777777777",orderId,recipientUserId:"88888888-8888-4888-8888-888888888888"};
  const at="2026-12-12T12:00:00Z",email="reader+orders@example.invalid";
  const auth={id:expected.recipientUserId,email,email_confirmed_at:"2026-12-10T12:00:00Z",is_anonymous:false};
  const profile={id:expected.recipientUserId,email,is_active:true};
  let reads=0,contacts=0;
  for(const locale of ["cs","en"] as const){
    for(const kind of ["seller-acceptance","payment-receipt"] as const){
      const paid=kind==="payment-receipt",bytes=Buffer.from("Původní potvrzení · ARTales\r\n\n","utf8");
      const document={ok:true,code:"document_materialized",queue_id:expected.queueId,order_id:orderId,
        kind:paid?"verified_payment":"seller_acceptance",locale,source_sha256:"a".repeat(64),
        document_format:paid?"artales-qr-payment-receipt-v1":"artales-qr-seller-acceptance-v1",
        document_sha256:createHash("sha256").update(bytes).digest("hex"),content_utf8_hex:bytes.toString("hex"),
        materialized_at:"2026-12-11T08:30:01.123456+00:00",content_type:"text/plain; charset=utf-8"};
      const row={ok:true,code:"email_job_awaiting_recipient",queue_id:expected.queueId,order_id:orderId,
        recipient_user_id:expected.recipientUserId,template_version:"artales-qr-document-email-v1",
        queued_at:document.materialized_at,document};
      const port:QrEmailPreparationPort={
        async readJob(id){reads++;assert.equal(id,expected.queueId);return row;},
        async readContact(id){contacts++;assert.equal(id,expected.recipientUserId);return {authUser:auth,profile};},
      };
      const p=await prepareQrResendEmail(expected,port,at);assert.ok(p.ok);
      const prepared=p.prepared;
      const body=JSON.parse(prepared.payloadJson);
      assert.equal(body.from,"ARTales <notifications@artales.net>");
      assert.deepEqual(body.to,[email]);assert.equal(body.reply_to,"info@artales.net");
      assert.equal(body.attachments.length,1);
      assert.equal(body.attachments[0].filename,qrOrderDocumentFilename(orderId,kind));
      assert.deepEqual(Buffer.from(body.attachments[0].content,"base64"),bytes);
      assert.equal(prepared.documentSha256,document.document_sha256);
      assert.equal(prepared.payloadSha256,createHash("sha256").update(prepared.payloadJson,"utf8").digest("hex"));
      assert.equal(prepared.idempotencyKey,"qr-document-email/v1/"+expected.queueId);
      assert.equal(prepared.emailConfirmedAt,auth.email_confirmed_at);
      assert.equal(prepared.observedAt,at);assert.ok(Object.isFrozen(prepared));
      assert.ok(body.html.includes('lang="'+locale+'"'));
      assert.ok(body.text.includes(locale==="cs"?"Příloha":"Attachment"));
      assert.ok(body.html.includes("info@artales.net")&&body.text.includes("info@artales.net"));
      assert.doesNotMatch(body.html,/<script[ >]|<img[ >]|<iframe[ >]|https?:\/\//i);
      assert.ok(!("sentAt" in prepared)&&!("deliveredAt" in prepared));
      assert.deepEqual(await prepareQrResendEmail(expected,port,at),p);
      const before=contacts;
      assert.deepEqual(await prepareQrResendEmail(expected,{...port,async readJob(){return {...row,recipient_user_id:orderId};}},at),
        {ok:false,reason:"invalid_email_job"});
      assert.equal(contacts,before);
      assert.deepEqual(await prepareQrResendEmail(expected,{...port,async readContact(){throw Error("unavailable");}},at),
        {ok:false,reason:"contact_unavailable"});
      assert.deepEqual(await prepareQrResendEmail(expected,{...port,async readContact(){return {authUser:{...auth,email_confirmed_at:null},profile};}},at),
        {ok:false,reason:"recipient_review_required"});
    }
  }
  assert.ok(reads>0&&contacts>0);
  assert.deepEqual(resolveQrEmailRecipient(expected.recipientUserId,auth,profile,at),{ok:true,email,emailConfirmedAt:auth.email_confirmed_at});
  for(const bad of [{...auth,id:orderId},{...auth,email_confirmed_at:null},{...auth,email_confirmed_at:"2026-12-13T00:00:00Z"},
    {...auth,is_anonymous:true},{...auth,deleted_at:at},{...auth,new_email:"new@example.invalid"},
    {...auth,banned_until:"2027-01-01T00:00:00Z"},{...auth,email_change:"new@example.invalid"}]){
    assert.deepEqual(resolveQrEmailRecipient(expected.recipientUserId,bad,profile,at),{ok:false,reason:"recipient_review_required"});
  }
  for(const bad of ["reader@example.invalid,other@example.invalid","Reader <reader@example.invalid>","reader@example.invalid\r\nBcc: other@example.invalid"," reader@example.invalid","a..b@example.invalid","a@-example.invalid"]){
    assert.deepEqual(resolveQrEmailRecipient(expected.recipientUserId,{...auth,email:bad},{...profile,email:bad},at),
      {ok:false,reason:"recipient_review_required"});
  }
  for(const bad of [null,{...profile,id:orderId},{...profile,is_active:false},{...profile,email:"other@example.invalid"}]){
    assert.deepEqual(resolveQrEmailRecipient(expected.recipientUserId,auth,bad,at),{ok:false,reason:"recipient_review_required"});
  }
  const server=readFileSync(new URL("../lib/qrCommunicationEmailPreparationServer.ts",import.meta.url),"utf8");
  assert.match(server,/import "server-only"/);
  assert.match(server,/artales_read_qr_document_email_job/);
  assert.match(server,/client\.auth\.admin\.getUserById\(userId\)/);
  assert.match(server,/\.select\("id,email,is_active"\)\.eq\("id",userId\)/);
  assert.doesNotMatch(server,/fetch\(|\.insert\(|\.update\(|\.delete\(|resend\.emails\.send|use server/);
});

test("pinning acknowledges only the exact prepared envelope, not sending or delivery",async()=>{
 const payloadJson='  {"synthetic":"exact bytes · ČR"}\n';
 const p={queueId:"77777777-7777-4777-8777-777777777777",orderId,
 recipientUserId:"88888888-8888-4888-8888-888888888888",documentSha256:"a".repeat(64),
 templateVersion:"artales-qr-document-email-v1",envelopeVersion:"artales-qr-resend-envelope-v1",
 emailConfirmedAt:"2026-12-10T12:00:00Z",observedAt:"2026-12-12T12:00:00Z",
 idempotencyKey:"qr-document-email/v1/77777777-7777-4777-8777-777777777777",
 payloadJson,payloadSha256:createHash("sha256").update(payloadJson,"utf8").digest("hex")} as const;
 const ack={ok:true,code:"email_envelope_pinned",queue_id:p.queueId,document_sha256:p.documentSha256,
 payload_sha256:p.payloadSha256,idempotency_key:p.idempotencyKey,pinned_at:"2026-12-12T12:00:01.123456+00:00"};
 const expected:QrEmailPinInput={p_queue_id:p.queueId,p_order_id:p.orderId,p_recipient_user_id:p.recipientUserId,
 p_document_sha256:p.documentSha256,p_payload_json:p.payloadJson,p_payload_sha256:p.payloadSha256,
 p_email_confirmed_at:p.emailConfirmedAt,p_contact_observed_at:p.observedAt};
 let writes=0;
 const success=await pinPreparedQrEmail(p,async input=>{writes++;assert.deepEqual(input,expected);return ack;});
 assert.deepEqual(success,{ok:true,queueId:p.queueId,payloadSha256:p.payloadSha256,pinnedAt:ack.pinned_at});
 assert.deepEqual(await pinPreparedQrEmail({...p,observedAt:"2026-12-13T12:00:00Z"},async()=>ack),success);
 for(const bad of [{...p,payloadJson:p.payloadJson+" "},{...p,idempotencyKey:"other"},{...p,emailConfirmedAt:"2027-01-01T00:00:00Z"}]){
 assert.deepEqual(await pinPreparedQrEmail(bad,async()=>{writes++;return ack;}),{ok:false,reason:"invalid_envelope"});}
 assert.equal(writes,1);
 for(const code of ["job_mismatch","envelope_conflict","invalid_envelope"] as const)
 assert.deepEqual(await pinPreparedQrEmail(p,async()=>({ok:false,code})),{ok:false,reason:code});
 for(const bad of [null,{...ack,queue_id:evidenceId},{...ack,payload_sha256:"b".repeat(64)},{...ack,idempotency_key:"other"},{...ack,pinned_at:"bad"},{...ack,delivered_at:p.observedAt}])
 assert.deepEqual(await pinPreparedQrEmail(p,async()=>bad),{ok:false,reason:"unknown_result"});
 assert.deepEqual(await pinPreparedQrEmail(p,async()=>{throw Error("transport lost");}),{ok:false,reason:"unknown_result"});
 const server=readFileSync(new URL("../lib/qrCommunicationEmailPinServer.ts",import.meta.url),"utf8");
 assert.match(server,/import "server-only"/);
 assert.match(server,/if\(!prepared\.ok\)return prepared/);
 assert.match(server,/\.rpc\("artales_pin_qr_document_email",input\)/);
 assert.doesNotMatch(server,/fetch\(|use server|resend\.emails\.send/);
});

test("Resend dispatch is disabled outside authorized configuration and records a single attempt",async()=>{
 const work={queueId:"77777777-7777-4777-8777-777777777777",orderId,recipientUserId:"88888888-8888-4888-8888-888888888888"};
 const payloadJson='{"synthetic":"ČR"}',at="2026-12-12T12:00:00Z";
 const p={...work,documentSha256:"a".repeat(64),templateVersion:"artales-qr-document-email-v1",envelopeVersion:"artales-qr-resend-envelope-v1",
 emailConfirmedAt:"2026-12-10T12:00:00Z",observedAt:at,idempotencyKey:"qr-document-email/v1/"+work.queueId,
 payloadJson,payloadSha256:createHash("sha256").update(payloadJson,"utf8").digest("hex")} as const;
 const pin={ok:true,code:"email_envelope_pinned",queue_id:work.queueId,order_id:orderId,recipient_user_id:work.recipientUserId,
 document_sha256:p.documentSha256,template_version:p.templateVersion,envelope_version:p.envelopeVersion,email_confirmed_at:p.emailConfirmedAt,
 contact_observed_at:"2026-12-12T11:00:00Z",pinned_at:"2026-12-12T11:00:01Z",payload_json:payloadJson,payload_sha256:p.payloadSha256,idempotency_key:p.idempotencyKey};
 const config={VERCEL_ENV:"production",ARTALES_TRANSACTIONAL_EMAIL_ENABLED:"true",RESEND_API_KEY:"re_synthetic"};
 let calls=0,begun=false,reads=0;let recorded:string|null=null;
 const port:QrEmailDispatchPort={
 async readPinned(){reads++;return pin;},
 async prepareFresh(){return {ok:true,prepared:p};},
 async begin(){if(begun)return {ok:false,code:"attempt_exists"};begun=true;return {ok:true,code:"email_attempt_started",queue_id:work.queueId,attempt_id:evidenceId,payload_sha256:p.payloadSha256,started_at:at};},
 async request(url,init){calls++;assert.equal(url,"https://api.resend.com/emails");assert.equal(init.body,payloadJson);assert.equal(init.redirect,"error");assert.equal(new Headers(init.headers).get("Idempotency-Key"),p.idempotencyKey);return Response.json({id:receiptId});},
 async record(input){recorded=input.p_outcome;return {ok:true,code:"email_attempt_result_recorded",queue_id:work.queueId,attempt_id:evidenceId,outcome:input.p_outcome,provider_message_id:input.p_provider_message_id,recorded_at:at};},
 now:()=>Date.parse(at),
 };
 assert.deepEqual(await dispatchPinnedQrEmail(work,{...config,VERCEL_ENV:"preview"},port),{ok:false,reason:"disabled"});
 assert.deepEqual(await dispatchPinnedQrEmail(work,{...config,ARTALES_TRANSACTIONAL_EMAIL_ENABLED:"false"},port),{ok:false,reason:"disabled"});
 assert.equal(reads,0);
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,{...port,async readPinned(){return {...pin,payload_json:"changed"};}}),{ok:false,reason:"envelope_mismatch"});
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,{...port,async begin(){throw Error("lost acknowledgement");}}),{ok:false,reason:"attempt_unconfirmed"});
 assert.equal(calls,0);
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,port),{ok:true,attemptId:evidenceId,outcome:"provider_accepted",providerMessageId:receiptId});
 assert.equal(recorded,"provider_accepted");
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,port),{ok:false,reason:"attempt_exists"});
 assert.equal(calls,1);
 begun=false;
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,{...port,async request(){calls++;throw Error("timeout");}}),{ok:true,attemptId:evidenceId,outcome:"unknown",providerMessageId:null});
 assert.equal(recorded,"unknown");
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,port),{ok:false,reason:"attempt_exists"});
 assert.equal(calls,2);
 begun=false;
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,{...port,async record(){throw Error("lost result");}}),{ok:false,reason:"result_unconfirmed"});
 assert.equal(calls,3);
 assert.deepEqual(await dispatchPinnedQrEmail(work,config,port),{ok:false,reason:"attempt_exists"});
 assert.equal(calls,3);
});

test("delivery webhook authenticates raw bytes before recording and retries unlinked events",async()=>{
 const now=Date.parse("2026-12-12T12:00:00Z"),ts=String(now/1000),id="msg_synthetic";
 const key=Buffer.alloc(32,7),secret="whsec_"+key.toString("base64");
 const raw=Buffer.from(JSON.stringify({type:"email.delivered",created_at:"2026-12-12T12:00:00Z",
 data:{email_id:receiptId,from:"notifications@artales.net",to:["reader@example.invalid"],subject:"ARTales"}}));
 const signature=createHmac("sha256",key).update(id+"."+ts+".").update(raw).digest("base64");
 const headers=new Headers({"svix-id":id,"svix-timestamp":ts,"svix-signature":"v1,"+signature});
 const checked=verifyQrDeliveryWebhook(raw,headers,secret,now);assert.ok(checked.ok&&checked.event);
 let calls=0;
 const record=async(event:NonNullable<typeof checked.event>)=>{calls++;return {ok:true,code:"delivery_event_recorded",event_id:event.p_event_id,provider_message_id:event.p_provider_message_id,event_type:event.p_event_type,payload_sha256:event.p_payload_sha256,queue_id:orderId};};
 assert.equal(await receiveQrDeliveryWebhook(Buffer.concat([raw,Buffer.from(" ")]),headers,secret,now,record),401);
 assert.equal(await receiveQrDeliveryWebhook(raw,headers,secret,now+301000,record),401);
 assert.equal(calls,0);
 assert.equal(await receiveQrDeliveryWebhook(raw,headers,secret,now,record),200);
 assert.equal(await receiveQrDeliveryWebhook(raw,headers,secret,now,async()=>({ok:false,code:"unlinked"})),503);
 assert.equal(await receiveQrDeliveryWebhook(raw,headers,secret,now,async()=>({ok:false,code:"event_conflict"})),409);
 assert.equal(calls,1);
});

test("administrator communication projection distinguishes missing attempts and manual reviews",()=>{
 const at="2026-12-12T12:00:00Z";
 const row={queue_id:evidenceId,kind:"seller_acceptance",locale:"cs",queued_at:at,document_ready:true,job_ready:true,pinned_at:null,attempt_started_at:null,attempt_outcome:null,provider_message_id:null,delivery:null,review_count:1,reviews:[{id:receiptId,actor_id:acceptanceId,review_kind:"contact_required",evidence_ref:"CI-ref",recorded_at:at}]};
 const result=parseQrOrderCommunication({ok:true,order_id:orderId,items:[row]},orderId);
 assert.equal(result[0].attemptOutcome,null);assert.equal(result[0].reviewCount,1);
 assert.throws(()=>parseQrOrderCommunication({ok:true,order_id:orderId,items:[{...row,attempt_outcome:"provider_accepted"}]},orderId));
 assert.throws(()=>parseQrOrderCommunication({ok:true,order_id:orderId,items:[{...row,payload_json:"private"}]},orderId));
 assert.equal(isQrReviewReference("person@example.invalid"),false);
 assert.equal(parseQrManualReviewAck({ok:true,code:"manual_review_recorded",queue_id:evidenceId,review_id:receiptId,review_kind:"contact_required",recorded_at:at},evidenceId,"contact_required").id,receiptId);
});

test("order email processing is gated, bounded, and isolates unsuccessful jobs",async()=>{
 const recipient="88888888-8888-4888-8888-888888888888";
 const row={queue_id:evidenceId,order_id:orderId,recipient_user_id:recipient,queued_at:"2026-12-12T12:00:00.000000Z"};
 const second={...row,queue_id:receiptId,queued_at:"2026-12-12T12:00:01.000000Z"};
 let reads=0,pins=0,sends=0;
 const port:QrEmailOrderPort={async list(){reads++;return {ok:true,has_more:false,items:[row,second]};},
 async pin(work){pins++;return {ok:work.queueId===second.queue_id};},
 async dispatch(){sends++;return {ok:true,attemptId:acceptanceId,outcome:"provider_accepted",providerMessageId:receiptId};}};
 assert.deepEqual(await processQrEmailOrder(orderId,false,port),{ok:false,reason:"disabled"});
 assert.equal(reads,0);
 assert.deepEqual(await processQrEmailOrder(orderId,true,{...port,async list(){return {ok:true,has_more:false,items:[{...row,order_id:acceptanceId}]};}}),{ok:false,reason:"discovery_unavailable"});
 assert.equal(pins,0);
 assert.deepEqual(await processQrEmailOrder(orderId,true,port),{ok:true,attempted:2,accepted:1,deferred:1});
 assert.equal(sends,1);
});
