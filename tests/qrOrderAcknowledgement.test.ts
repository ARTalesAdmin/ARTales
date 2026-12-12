import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { hashLegalDocument } from "../lib/legalDocumentRegistry";
import { parseQrOrderAcknowledgement, qrOrderAcknowledgementFilename, renderQrOrderAcknowledgementV1,
  QR_ORDER_ACKNOWLEDGEMENT_FORMAT } from "../lib/qrOrderAcknowledgement";

const orderId="33333333-3333-4333-8333-333333333333", evidenceId="44444444-4444-4444-8444-444444444444";
const reviewId="22222222-2222-4222-8222-222222222222", digest="a".repeat(64);
const doc=(id:string,content:string)=>({id,content,sha256:hashLegalDocument(content)});
const review={
  review_id:reviewId,review_digest:digest,locale:"cs",prepared_at:"2026-12-10T12:00:00.123456+00:00",
  expires_at:"2026-12-10T12:30:00.123456+00:00",
  offer:{kind:"credit_topup",package_code:"credit_5",country:"CZ",rail:"cz_domestic_qr",currency:"CZK",
    amount_cents:12501,base_eur_cents:500,credit_amount:5,title:"Dobití ARTales · 5 AT"},
  merchant:{id:"ci-merchant-v1",brand:"ARTales",legalName:"CI seller one",registrationNumber:"00000000",
    street:"Test 1",postalCode:"000 00",city:"Test",countryCode:"CZ",email:"test@example.invalid",phone:"000"},
  terms:doc("ci-terms-v1:cs","# Původní podmínky\n\nPřesné znění.\n"),
  consumer_rights:doc("ci-rights-v1:cs","# Původní práva\n"),
  terms_action_text:"Souhlasím s uvedenými obchodními podmínkami.",
  binding_action_text:"Objednávka zavazující k platbě",early_supply:"not_requested",
};
const evidence={ok:true,code:"order_confirmation_recorded",order_id:orderId,evidence_id:evidenceId,
  confirmed_at:"2026-12-10T13:02:00.456789+01:00",terms_accepted:true,binding_action_confirmed:true,review};

test("only exact owned order evidence with both affirmative actions is accepted",()=>{
  const parsed=parseQrOrderAcknowledgement(evidence,orderId);
  assert.ok(parsed.ok);
  assert.equal(parsed.acknowledgement.recordedAt,"2026-12-10T12:02:00.456Z");
  for (const bad of [{...evidence,order_id:reviewId},{...evidence,evidence_id:"x"},
    {...evidence,terms_accepted:false},{...evidence,binding_action_confirmed:null},
    {...evidence,confirmed_at:"2026-12-10T11:00:00Z"},
    {...evidence,confirmed_at:"2026-12-10T13:00:00Z"},
    {...evidence,confirmed_at:"December 10, 2026"},
    {...evidence,review:{...review,terms:{...review.terms,content:"changed"}}},
    {...evidence,review:{...review,merchant:{...review.merchant,legalName:"CI\nFake paid"}}},
    {...evidence,review:{...review,early_supply:"waived"}},
    {...evidence,paid_at:"2026-12-10T12:03:00Z"},{...evidence,seller_accepted_at:"2026-12-10T12:03:00Z"}]) {
    assert.deepEqual(parseQrOrderAcknowledgement(bad,orderId),{ok:false,reason:"unknown_result"});
  }
  assert.equal(parseQrOrderAcknowledgement(evidence,reviewId).ok,false);
  assert.deepEqual(parseQrOrderAcknowledgement({ok:false,code:"historical_evidence_unavailable"},orderId),
    {ok:false,reason:"historical_evidence_unavailable"});
  assert.deepEqual(parseQrOrderAcknowledgement({ok:false,code:"order_not_found"},orderId),
    {ok:false,reason:"order_not_found"});
  assert.deepEqual(parseQrOrderAcknowledgement({ok:false,code:"private details"},orderId),
    {ok:false,reason:"unknown_result"});
});

test("CS acknowledgement V1 is deterministic, exact historical text and amount, no current claims",()=>{
  const parsed=parseQrOrderAcknowledgement(evidence,orderId);
  assert.ok(parsed.ok);
  const copy=renderQrOrderAcknowledgementV1(parsed.acknowledgement);
  assert.equal(copy,renderQrOrderAcknowledgementV1(parsed.acknowledgement));
  assert.ok(copy.includes("Potvrzení doručení objednávky"));
  assert.ok(copy.includes("125,01 CZK"));
  assert.ok(copy.includes("5 AT"));
  assert.ok(copy.includes("CI seller one"));
  assert.ok(copy.includes(evidenceId));
  assert.ok(copy.includes("2026-12-10T12:02:00.456Z"));
  assert.ok(copy.includes(QR_ORDER_ACKNOWLEDGEMENT_FORMAT));
  assert.ok(copy.includes(review.terms.content));
  assert.ok(copy.includes(review.terms.sha256));
  assert.ok(copy.includes(review.consumer_rights.content));
  assert.ok(copy.includes(review.consumer_rights.sha256));
  assert.ok(copy.includes("nepotvrzuje přijetí objednávky prodávajícím"));
  assert.ok(copy.includes("Nejde o doklad o zaplacení ani daňový doklad."));
  assert.ok(copy.includes("Žádost o okamžité plnění nebyla"));
  assert.ok(!copy.includes("IBAN"));
  assert.equal(qrOrderAcknowledgementFilename(orderId),"ARTales-order-"+orderId+"-acknowledgement-v1.txt");
  assert.throws(()=>qrOrderAcknowledgementFilename('bad"\r\n'),/Invalid order identity/);
});

test("EN support snapshot contains exact EUR and no falsely issued AT",()=>{
  const en={...review,locale:"en",offer:{...review.offer,kind:"support",package_code:"support_5",country:"DE",
    rail:"sepa_qr",currency:"EUR",amount_cents:500,credit_amount:null,title:"ARTales support · €5.00"},
    terms:doc("ci-terms-v1:en","Original terms\n"),consumer_rights:doc("ci-rights-v1:en","Original rights\n"),
    terms_action_text:"I agree to the stated terms of sale.",binding_action_text:"Order with obligation to pay"};
  const parsed=parseQrOrderAcknowledgement({...evidence,review:en},orderId);
  assert.ok(parsed.ok);
  const copy=renderQrOrderAcknowledgementV1(parsed.acknowledgement);
  assert.ok(copy.includes("Total amount at submission: 5.00 EUR"));
  assert.ok(copy.includes("One-time voluntary support"));
  assert.ok(copy.includes("not proof of payment or a tax invoice"));
  assert.ok(!copy.includes("Ordered credits:"));
  assert.ok(copy.includes(en.terms.content));
});

test("download route is private, read-only, own authenticated RPC; closed order history remains reachable",()=>{
  const read=(path:string)=>readFileSync(new URL("../"+path,import.meta.url),"utf8");
  const server=read("lib/qrOrderAcknowledgementServer.ts");
  assert.match(server,/getCurrentProfile\(\)/);
  assert.match(server,/isActiveProfile\(actor\)/);
  assert.match(server,/p_user_id:actor\.id,p_order_id:canonicalOrderId/);
  assert.match(server,/\.rpc\("artales_read_own_qr_contract_evidence"/);
  assert.doesNotMatch(server,/\.from\(|\.(insert|update|upsert|delete)\(|artales_confirm_qr_contract_review/);
  const route=read("app/api/payments/qr/[orderId]/acknowledgement/route.ts");
  assert.match(route,/await readQrOrderAcknowledgement\(orderId\)/);
  assert.match(route,/"Cache-Control":"private, no-store, max-age=0"/);
  assert.match(route,/"Content-Type":"text\/plain; charset=utf-8"/);
  assert.match(route,/"Content-Disposition":'attachment;/);
  assert.doesNotMatch(route,/export async function (POST|PUT|PATCH|DELETE)|createAdminClient\(/);
  assert.match(route,/historical_evidence_unavailable"\)\s*return new Response\("Not found",\{status:404/);
  const page=read("app/checkout/qr/page.tsx");
  assert.match(page,/readQrOrderAcknowledgement\(order\.id\)/);
  assert.match(page,/acknowledgement\.ok \? /);
  assert.match(page,/\/acknowledgement\x60\} download/);
  assert.match(read("app/account/credits/page.tsx"),/Detail objednávky a dokumenty/);
});
