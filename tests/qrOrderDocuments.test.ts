import { test } from "node:test";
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
  assert.match(route,/"Cache-Control":"private, no-store, max-age=0"/);
  assert.match(route,/"Content-Disposition":'attachment;/);
  assert.match(route,/if\(kind==="seller-acceptance"\)/);
  assert.match(route,/if\(kind==="payment-receipt"\)/);
  assert.doesNotMatch(route,/createAdminClient\(|export async function (POST|PUT|PATCH|DELETE)/);
  const page=read("app/checkout/qr/page.tsx");
  assert.match(page,/readQrSellerAcceptance\(order\.id\)/);
  assert.match(page,/readQrPaymentReceipt\(order\.id\)/);
});
