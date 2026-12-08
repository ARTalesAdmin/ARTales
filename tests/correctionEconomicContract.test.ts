import { test } from "node:test";
import assert from "node:assert/strict";
import { parseCorrectionDossier, parseCorrectionDismissal, normalizeCorrectionReviewReference } from "../lib/correctionEconomicContract";
const caseId="c2500000-0000-4000-8000-000000000001";
const orderId="c2500000-0000-4000-8000-000000000002";
const emissionId="c2500000-0000-4000-8000-000000000003";
const debitId="c2500000-0000-4000-8000-000000000004";
const sample={ok:true,case_id:caseId,order_id:orderId,reason:"payment_failure",original_outcome:"review_required",
  provenance:"allocated",emission_id:emissionId,issued_at:5,remaining_at:3,held_at:3,
  allocations:[{debit_id:debitId,source:"credit_spend",kind:"membership_activation",allocated_at:2,debit_at:2,
    entitlement_id:orderId,allowance_id:emissionId,member_claims:[]}],resolution_id:null,resolution:null,review_reference:null,
  held_at_released:null,resolved_at:null,can_dismiss:true,external_refund:"not_performed"};
test("dossier verifies exact quantities, scope and no claimed cash refund",()=>{
  assert.equal(parseCorrectionDossier(sample,caseId).heldAt,3);
  for(const bad of [{...sample,held_at:4},{...sample,remaining_at:4},{...sample,allocations:[]},{...sample,external_refund:"refunded"},{...sample,case_id:orderId}]){
    assert.throws(()=>parseCorrectionDossier(bad,caseId));
  }
  const legacy={...sample,provenance:"unclassified_history",remaining_at:null,held_at:0,allocations:[],can_dismiss:false};
  assert.equal(parseCorrectionDossier(legacy,caseId).remainingAt,null);
});
test("resolution requires exact case, successful typed result and opaque reference",()=>{
  assert.equal(normalizeCorrectionReviewReference("review-001"),"review-001");
  assert.equal(normalizeCorrectionReviewReference("bank data with spaces"),null);
  const valid={ok:true,code:"dismissed_after_review",case_id:caseId,resolution_id:orderId,held_at_released:3,external_refund:"not_performed"};
  assert.equal(parseCorrectionDismissal(valid,caseId).heldAtReleased,3);
  assert.throws(()=>parseCorrectionDismissal({...valid,ok:false},caseId));
  assert.throws(()=>parseCorrectionDismissal({...valid,case_id:orderId},caseId));
});
