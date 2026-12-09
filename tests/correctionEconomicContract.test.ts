import { test } from "node:test";
import assert from "node:assert/strict";
import { parseCorrectionDossier, parseCorrectionDismissal, normalizeCorrectionReviewReference, parseCorrectionSettlement } from "../lib/correctionEconomicContract";
const caseId="c2500000-0000-4000-8000-000000000001";
const orderId="c2500000-0000-4000-8000-000000000002";
const emissionId="c2500000-0000-4000-8000-000000000003";
const debitId="c2500000-0000-4000-8000-000000000004";
const sample={ok:true,case_id:caseId,order_id:orderId,reason:"payment_failure",original_outcome:"review_required",
  provenance:"allocated",emission_id:emissionId,issued_at:5,remaining_at:3,held_at:3,
  returned_allocations:[], allocations:[{debit_id:debitId,source:"credit_spend",kind:"membership_activation",allocated_at:2,debit_at:2,
    entitlement_id:orderId,allowance_id:emissionId,member_claims:[]}],resolution_id:null,resolution:null,review_reference:null,
  held_at_released:null,resolved_at:null,can_dismiss:true,can_replace:true,can_reverse:true,
  replacement_amount_minor:null,replacement_currency:null,reversal_id:null,reversed_at_credit:null,unsettled_at_credit:null,external_refund:"not_performed"};
test("dossier verifies exact quantities, scope and no claimed cash refund",()=>{
  assert.equal(parseCorrectionDossier(sample,caseId).heldAt,3);
  for(const bad of [{...sample,held_at:4},{...sample,remaining_at:4},{...sample,allocations:[]},{...sample,external_refund:"refunded"},{...sample,case_id:orderId}]){
    assert.throws(()=>parseCorrectionDossier(bad,caseId));
  }
  const legacy={...sample,provenance:"unclassified_history",remaining_at:null,held_at:0,allocations:[],can_dismiss:false,can_replace:false,can_reverse:false};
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

test("replacement is not new issuance and partial reversal remains explicitly unresolved",()=>{
  const replacement={ok:true,code:"replacement_verified",case_id:caseId,resolution_id:orderId,held_at_released:3,
    replacement_amount_minor:500,replacement_currency:"EUR",reversal_id:null,reversed_at_credit:null,unsettled_at_credit:null,external_refund:"not_performed"};
  assert.equal(parseCorrectionSettlement(replacement,caseId,"replacement_verified").heldAtReleased,3);
  assert.throws(()=>parseCorrectionSettlement({...replacement,replacement_currency:null},caseId,"replacement_verified"));
  const reversal={...replacement,code:"remaining_reversed",held_at_released:0,replacement_amount_minor:null,replacement_currency:null,
    reversal_id:orderId,reversed_at_credit:3,unsettled_at_credit:2};
  assert.equal(parseCorrectionSettlement(reversal,caseId,"remaining_reversed").heldAtReleased,0);
  assert.throws(()=>parseCorrectionSettlement({...reversal,unsettled_at_credit:null},caseId,"remaining_reversed"));
  const resolved={...sample,held_at:0,remaining_at:0,can_dismiss:false,can_replace:false,can_reverse:false,
    resolution_id:orderId,resolution:"remaining_reversed",review_reference:"review-001",resolved_at:"2026-12-08T10:00:00Z",
    held_at_released:0,reversal_id:orderId,reversed_at_credit:3,unsettled_at_credit:2,
    allocations:[...sample.allocations,{debit_id:orderId,source:"admin_adjustment",kind:null,allocated_at:3,debit_at:3,
      entitlement_id:null,allowance_id:null,member_claims:[]}]};
  assert.equal(parseCorrectionDossier(resolved,caseId).unsettledAtCredit,2);
  assert.throws(()=>parseCorrectionDossier({...resolved,unsettled_at_credit:0},caseId));
});
