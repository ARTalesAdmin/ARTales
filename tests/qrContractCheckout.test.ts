import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { hashQrDocument } from "../lib/qrContractCheckout";
import { parseQrContractOffer, sameQrContractOffer, parseQrContractReview, parseQrReviewOutcome,
  parseQrConfirmationOutcome, parseQrConfirmationFields, readQrSelectionField, type QrContractOffer } from "../lib/qrContractCheckout";

const reviewId="22222222-2222-4222-8222-222222222222",orderId="33333333-3333-4333-8333-333333333333";
const requestKey="request-key-123";
const evidenceId="44444444-4444-4444-8444-444444444444",digest="a".repeat(64),at="2026-12-10T12:00:00.123456+00:00";
const offer:QrContractOffer={kind:"credit_topup",package_code:"credit_5",country:"CZ",rail:"cz_domestic_qr",currency:"CZK",
 amount_cents:12500,base_eur_cents:500,credit_amount:5,title:"Dobití ARTales · 5 AT"};
const doc=(id:string,content:string)=>({id,content,sha256:hashQrDocument(content)});
const review={review_id:reviewId,review_digest:digest,locale:"cs",prepared_at:at,expires_at:"2026-12-10T12:30:00.123456+00:00",offer,
 merchant:{id:"ci-merchant-v1",brand:"ARTales",legalName:"CI seller",legalForm:"sole-trader",registrationNumber:"00000000",street:"Test 1",postalCode:"000 00",city:"Test",countryCode:"CZ",email:"test@example.invalid",phone:"000"},
 terms:doc("ci-terms-v1:cs","# Podmínky\n"),consumer_rights:doc("ci-rights-v1:cs","# Práva\n"),
 terms_action_text:"Souhlasím s uvedenými obchodními podmínkami.",binding_action_text:"Objednávka zavazující k platbě",early_supply:"not_requested"};
test("strict offer parsing, supported rails, exact equality",()=>{
 assert.deepEqual(parseQrContractOffer(offer),offer);
 const support={...offer,kind:"support",country:"DE",currency:"EUR",rail:"sepa_qr",amount_cents:500,credit_amount:null};
 assert.ok(parseQrContractOffer(support));
 for(const bad of [{...offer,currency:"EUR"},{...offer,amount_cents:0},{...offer,amount_cents:1.5},
  {...offer,credit_amount:null},{...support,credit_amount:1},{...support,amount_cents:501},{...offer,actor_id:reviewId}])
   assert.equal(parseQrContractOffer(bad),null);
 assert.ok(sameQrContractOffer(offer,{...offer}));
 assert.equal(sameQrContractOffer(offer,{...offer,amount_cents:12600}),false);
});
test("exact document bytes, seller, locale, explicit action, no implied waiver",()=>{
 assert.deepEqual(parseQrContractReview(review),review);
 const en={...review,locale:"en",terms:doc("ci-terms-v1:en","Terms"),consumer_rights:doc("ci-rights-v1:en","Rights"),
  terms_action_text:"I agree to the stated terms of sale.",binding_action_text:"Order with obligation to pay"};
 assert.ok(parseQrContractReview(en));
 for(const bad of [{...review,merchant:{...review.merchant,legalName:null}},{...review,locale:"en"},
  {...review,terms:{...review.terms,content:"changed"}},{...review,terms:doc("ci-terms-v1-draft-20261209:cs","draft")},
  {...review,merchant:{...review.merchant,legalForm:"unknown"}}, {...review,terms:doc("draft-terms:cs","draft")},
  {...review,expires_at:at},{...review,binding_action_text:"Continue"},{...review,early_supply:"waived"},
  {...review,review_digest:"invalid"},{...review,consumer_rights:review.terms}])
   assert.equal(parseQrContractReview(bad),null);
});
test("prepare matches canonical offer, read matches review, confirmed recovery bound to ID",()=>{
 const raw={ok:true,code:"review_prepared",review};
 assert.ok(parseQrReviewOutcome(raw,{offer,locale:"cs",requestKey}).ok);
 assert.deepEqual(parseQrReviewOutcome(raw,{offer:{...offer,amount_cents:12600},locale:"cs",requestKey}),{ok:false,reason:"unknown_result"});
 assert.deepEqual(parseQrReviewOutcome(raw,{reviewId:orderId}),{ok:false,reason:"unknown_result"});
 assert.ok(parseQrReviewOutcome(raw,{reviewId}).ok);
 assert.deepEqual(parseQrReviewOutcome({ok:false,code:"documents_unavailable"},{offer,locale:"cs",requestKey}),{ok:false,reason:"documents_unavailable"});
 assert.deepEqual(parseQrReviewOutcome({ok:false,code:"already_confirmed",order_id:orderId},{offer,locale:"cs",requestKey}),{ok:false,reason:"unknown_result"});
 const confirmed={ok:true,code:"order_confirmed",review_id:reviewId,review_digest:digest,order_id:orderId,evidence_id:evidenceId,confirmed_at:at,offer,locale:"cs",request_key:requestKey};
 assert.deepEqual(parseQrReviewOutcome(confirmed,{reviewId}),{ok:true,stage:"confirmed",orderId,reviewId,reviewDigest:digest});
 assert.equal(parseQrReviewOutcome(confirmed,{reviewId:orderId}).ok,false);
 assert.deepEqual(parseQrConfirmationOutcome(confirmed,{reviewId,reviewDigest:digest}),{ok:true,stage:"confirmed",orderId,reviewId,reviewDigest:digest});
 assert.ok(parseQrReviewOutcome(confirmed,{offer,locale:"cs",requestKey}).ok);
 assert.ok(parseQrReviewOutcome(confirmed,{offer:{...offer,amount_cents:12600},locale:"en",requestKey}).ok);
 assert.equal(parseQrReviewOutcome({...confirmed,request_key:"different-key"},{offer,locale:"cs",requestKey}).ok,false);
 assert.equal(parseQrReviewOutcome({...confirmed,offer:{...offer,package_code:"credit_10"}},{offer,locale:"cs",requestKey}).ok,false);
 assert.equal(parseQrConfirmationOutcome(confirmed,{reviewId:orderId,reviewDigest:digest}).ok,false);
 assert.equal(parseQrConfirmationOutcome(confirmed,{reviewId,reviewDigest:"b".repeat(64)}).ok,false);
 assert.equal(parseQrConfirmationOutcome({...confirmed,evidence_id:null}).ok,false);
 assert.equal(parseQrConfirmationOutcome({ok:true,code:"order_created",order_id:orderId}).ok,false);
});
test("confirmation requires unique affirmative controls, never trusts price or actor fields",()=>{
 const form=new FormData();
 form.set("review_id",reviewId);form.set("review_digest",digest);form.set("terms_accepted","yes");
 assert.equal(parseQrConfirmationFields(form),null);
 form.set("binding_action","confirm");form.set("amount_cents","1");form.set("actor_id",orderId);form.set("early_supply","waived");
 assert.deepEqual(parseQrConfirmationFields(form),{reviewId,reviewDigest:digest,termsAccepted:true,bindingConfirmed:true});
 form.append("terms_accepted","yes");
 assert.equal(parseQrConfirmationFields(form),null);
 form.delete("terms_accepted");form.set("terms_accepted","on");
 assert.equal(parseQrConfirmationFields(form),null);
 form.set("package_code","credit_5");assert.equal(readQrSelectionField(form,"package_code"),"credit_5");
 form.append("package_code","credit_10");assert.equal(readQrSelectionField(form,"package_code"),"");
});
test("wired routes use a read-only review and no legacy direct order creator",()=>{
 const read=(path:string)=>readFileSync(new URL("../"+path,import.meta.url),"utf8");
 for(const path of ["app/checkout/credits/actions.ts","app/checkout/support/actions.ts"]){
   assert.match(read(path),/prepareQrContractReview/);assert.doesNotMatch(read(path),/createManualQrOrder/);
 }
 const page=read("app/checkout/review/page.tsx"),action=read("app/checkout/review/actions.ts");
 assert.match(page,/await readQrContractReview\(params\.review\)/);
 assert.ok(page.indexOf("!MANUAL_QR_PURCHASES_OPEN")<page.indexOf("await readQrContractReview("));
 assert.doesNotMatch(page,/await (prepareQrContractReview|confirmQrContractReview)\(/);
 assert.match(page,/name="terms_accepted" value="yes" required/);
 assert.doesNotMatch(page,/defaultChecked|name="amount_cents"|name="actor_id"/);
 assert.match(page,/name="binding_action" value="confirm"/);
 assert.match(action,/parseQrConfirmationFields/);
 assert.match(action,/redirect\(reviewPath\+"&error="/);
 const server=read("lib/qrContractCheckoutServer.ts");
 assert.match(server,/getCurrentProfile\(\)/);
 for (const name of ["prepareQrContractReview","readQrContractReview","confirmQrContractReview"]) {
   const body=server.split(`export async function ${name}(`)[1]?.split("export async function ")[0];
   assert.ok(body);
   assert.ok(body.indexOf("!MANUAL_QR_PURCHASES_OPEN")>=0 && body.indexOf("!MANUAL_QR_PURCHASES_OPEN")<body.indexOf("await activeAccount()"));
 }
 assert.match(server,/isProfileComplete\(profile\)/);
 assert.match(server,/p_current_offer:resolved\.offer/);
 assert.match(server,/sameQrContractOffer\(resolved\.offer,review\.offer\)/);
 assert.doesNotMatch(server,/artales_create_manual_qr_order/);
 assert.doesNotMatch(read("lib/manualQrPayments.ts"),/artales_create_manual_qr_order/);
});

