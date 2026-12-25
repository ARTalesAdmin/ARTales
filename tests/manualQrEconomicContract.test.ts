import assert from "node:assert/strict";
import test from "node:test";
import {normalizeQrRequestKey,parseQrPaymentEvidence,parseQrCheckoutResult,parseQrPendingResult,parseQrFulfillmentResult,qrRetrySelection,isCorrectionReason,parseQrCorrectionResult,parseCorrectionCase} from "../lib/manualQrEconomicContract";
const orderId="c2000000-0000-4000-8000-000000000001";
const emissionId="c2000000-0000-4000-8000-000000000002";
const evidence={reference:"BANK-unique-identifier",amount:"125,00",currency:"CZK",attested:"yes"};
test("strict payment evidence and exact minor units",()=>{
  const parsed=parseQrPaymentEvidence(evidence);
  assert.equal(parsed?.amountMinor,12500);
  assert.equal(parsed?.currency,"CZK");
  assert.match(parsed?.paymentId??"",/^manual_qr_sha256:[a-f0-9]{64}$/);
  assert.ok(!parsed?.paymentId.includes(evidence.reference));
  assert.equal(parseQrPaymentEvidence({...evidence,amount:"125.0"})?.paymentId,parsed?.paymentId);
  assert.equal(parseQrPaymentEvidence({...evidence,amount:"0,01"})?.amountMinor,1);
  assert.equal(parseQrPaymentEvidence({...evidence,amount:"21474836.47"})?.amountMinor,2147483647);
  for(const amount of ["0","-1","1.001","1e3","1,000.00","21474836.48","1 000","NaN",""]) assert.equal(parseQrPaymentEvidence({...evidence,amount}),null);
  for(const reference of ["","abc","line\nbreak","space separated","a".repeat(201)]) assert.equal(parseQrPaymentEvidence({...evidence,reference}),null);
  assert.equal(parseQrPaymentEvidence({...evidence,attested:""}),null);
  assert.equal(parseQrPaymentEvidence({...evidence,currency:"USD"}),null);
  assert.notEqual(parseQrPaymentEvidence({...evidence,reference:"BANK-other-identifier"})?.paymentId,parsed?.paymentId);
});
test("request key and exact retry selection",()=>{
  assert.equal(normalizeQrRequestKey("credit_5-abc123"),"credit_5-abc123");
  for(const key of [null,"",["valid-looking"],"bad key 123","a".repeat(121)]) assert.equal(normalizeQrRequestKey(key),null);
  assert.deepEqual(qrRetrySelection({package:"credit_5",country:"CZ",retry:"credit_5-abc123"}),{packageCode:"credit_5",country:"CZ",key:"credit_5-abc123"});
  assert.equal(qrRetrySelection({package:"../credit",country:"CZ",retry:"credit_5-abc123"}),null);
});
test("strict RPC outcomes and fail-closed error mapping",()=>{
  assert.deepEqual(parseQrCheckoutResult({ok:true,code:"order_created",order_id:orderId,reused:true}),{ok:true,orderId,reused:true});
  assert.deepEqual(parseQrCheckoutResult({ok:false,code:"request_conflict"}),{ok:false,reason:"request_conflict"});
  assert.deepEqual(parseQrCheckoutResult({ok:true,order_id:orderId}),{ok:false,reason:"unknown_result"});
  assert.deepEqual(parseQrPendingResult({ok:true,code:"payment_reported"},"user_cancel"),{ok:false,reason:"unknown_result"});
  assert.deepEqual(parseQrPendingResult({ok:true,code:"cancelled"},"admin_cancel_pending"),{ok:true});
  assert.deepEqual(parseQrFulfillmentResult({ok:true,code:"fulfilled",order_id:orderId,emission_id:emissionId,issued_at_credit:5},orderId),{ok:true,emissionId,issuedAt:5});
  assert.deepEqual(parseQrFulfillmentResult({ok:true,code:"fulfilled",order_id:orderId,emission_id:null,issued_at_credit:0},orderId),{ok:true,emissionId:null,issuedAt:0});
  assert.deepEqual(parseQrFulfillmentResult({ok:true,code:"fulfilled",order_id:orderId,emission_id:null,issued_at_credit:5},orderId),{ok:false,reason:"unknown_result"});
  assert.deepEqual(parseQrFulfillmentResult({ok:false,code:"payment_identity_conflict"},orderId),{ok:false,reason:"payment_identity_conflict"});
  assert.deepEqual(parseQrFulfillmentResult({ok:false,code:"untrusted secret"},orderId),{ok:false,reason:"unknown_result"});
});

test("correction result binds case, order, original emission and actual internal effect",()=>{
  const caseId="c2000000-0000-4000-8000-000000000003";
  const reversalId="c2000000-0000-4000-8000-000000000004";
  const raw={ok:true,code:"internal_corrected",case_id:caseId,order_id:orderId,review_reason:null,emission_id:emissionId,reversal_id:reversalId,reversed_at_credit:5,external_refund:"not_performed"};
  assert.ok(isCorrectionReason("fraud"));
  assert.equal(isCorrectionReason(""),false);
  assert.equal(isCorrectionReason("other"),false);
  const corrected=parseQrCorrectionResult(raw,orderId);
  assert.ok(corrected.ok && corrected.outcome==="internal_corrected" && corrected.reversedAt===5);
  for (const changed of [{external_refund:"completed"},{order_id:emissionId},{reversed_at_credit:0},{reversal_id:null},{review_reason:"unproven_emission"}]) {
    assert.deepEqual(parseQrCorrectionResult({...raw,...changed},orderId),{ok:false,reason:"unknown_result"});
  }
  const review={...raw,code:"review_required",review_reason:"allocation_or_consumption_review",reversal_id:null,reversed_at_credit:0};
  const pending=parseQrCorrectionResult(review,orderId);
  assert.ok(pending.ok && pending.outcome==="review_required" && pending.reversedAt===0);
  assert.deepEqual(parseQrCorrectionResult({...review,reversed_at_credit:1},orderId),{ok:false,reason:"unknown_result"});
  assert.deepEqual(parseQrCorrectionResult({ok:false,code:"correction_reason_conflict"},orderId),{ok:false,reason:"correction_reason_conflict"});
  for(const code of ["withdrawal_case_exists","withdrawal_case_required"]) assert.deepEqual(parseQrCorrectionResult({ok:false,code},orderId),{ok:false,reason:code});
  const row={...review,id:caseId,outcome:review.code,reason:"fraud",created_at:"2025-01-01T10:00:00Z"};
  assert.equal(parseCorrectionCase(row)?.caseId,caseId);
  assert.equal(parseCorrectionCase({...row,reason:"unknown"}),null);
  assert.equal(parseCorrectionCase({...row,created_at:"bad"}),null);
});
