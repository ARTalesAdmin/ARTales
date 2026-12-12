// No untrusted result may render a successful correction or false zero.
import { isQrOrderId, isCorrectionReason, type CorrectionReason } from "./manualQrEconomicContract";
type MemberClaim = { debitId:string; quantity:number; entitlementId:string|null };
export type CorrectionAllocation = {
  debitId:string; source:string; kind:string|null; allocatedAt:number; debitAt:number;
  entitlementId:string|null; allowanceId:string|null; memberClaims:MemberClaim[];
};
export type CorrectionDossier = {
  caseId:string; orderId:string; reason:CorrectionReason; originalOutcome:"review_required"|"internal_corrected";
  provenance:"allocated"|"unclassified_history"|"no_proven_emission"; emissionId:string|null;
  issuedAt:number|null; remainingAt:number|null; heldAt:number; allocations:CorrectionAllocation[];
  returnedAllocations:{debitId:string;creditId:string;quantity:number;caseId:string}[];
  resolutionId:string|null; resolution:"dismissed_after_review"|"replacement_verified"|"remaining_reversed"|null; reviewReference:string|null;
  heldAtReleased:number|null; resolvedAt:string|null; canDismiss:boolean; canReplace:boolean; canReverse:boolean;
  replacementAmountMinor:number|null; replacementCurrency:string|null; reversalId:string|null;
  reversedAtCredit:number|null; unsettledAtCredit:number|null;
};
function obj(value:unknown):Record<string,unknown> {
  if (!value || typeof value!=="object" || Array.isArray(value)) throw new Error("Malformed correction evidence");
  return value as Record<string,unknown>;
}
function total(value:unknown):number {
  if (typeof value!=="number" || !Number.isSafeInteger(value) || value<0) throw new Error("Invalid correction quantity");
  return value;
}
function maybeTotal(value:unknown) { return value===null ? null : total(value); }
function id(value:unknown):string { if (!isQrOrderId(value)) throw new Error("Invalid correction identity"); return value; }
function maybeId(value:unknown) { return value===null ? null : id(value); }
function str(value:unknown):string { if(typeof value!=="string" || !value) throw new Error("Invalid correction evidence"); return value; }
function maybeStr(value:unknown) { return value===null ? null : str(value); }
function array(value:unknown):unknown[] { if(!Array.isArray(value)) throw new Error("Malformed allocation list"); return value; }
export function parseCorrectionDossier(value:unknown,caseId:string):CorrectionDossier {
  const d=obj(value);
  if (d.ok!==true || d.case_id!==caseId || d.external_refund!=="not_performed" || !isCorrectionReason(d.reason)
    || (d.original_outcome!=="review_required" && d.original_outcome!=="internal_corrected")
    || (d.provenance!=="allocated" && d.provenance!=="unclassified_history" && d.provenance!=="no_proven_emission")
    || (d.resolution!==null && d.resolution!=="dismissed_after_review" && d.resolution!=="replacement_verified" && d.resolution!=="remaining_reversed")
    || typeof d.can_dismiss!=="boolean" || typeof d.can_replace!=="boolean" || typeof d.can_reverse!=="boolean") throw new Error("Correction dossier unavailable");
  const allocations=array(d.allocations).map(value=>{
    const a=obj(value);
    const result={debitId:id(a.debit_id),source:str(a.source),kind:maybeStr(a.kind),allocatedAt:total(a.allocated_at),debitAt:total(a.debit_at),
      entitlementId:maybeId(a.entitlement_id),allowanceId:maybeId(a.allowance_id),
      memberClaims:array(a.member_claims).map(value=>{const m=obj(value);return {debitId:id(m.debit_id),quantity:total(m.quantity),entitlementId:maybeId(m.entitlement_id)};})};
    if(result.allocatedAt===0 || result.debitAt<result.allocatedAt || result.memberClaims.some(m=>m.quantity===0)) throw new Error("Invalid allocation quantities");
    return result;
  });
  const result:CorrectionDossier={caseId:id(d.case_id),orderId:id(d.order_id),reason:d.reason,originalOutcome:d.original_outcome,provenance:d.provenance,
    emissionId:maybeId(d.emission_id),issuedAt:maybeTotal(d.issued_at),remainingAt:maybeTotal(d.remaining_at),heldAt:total(d.held_at),allocations,
    returnedAllocations:array(d.returned_allocations).map(value=>{const x=obj(value),quantity=total(x.quantity);if(!quantity)throw new Error("Invalid returned allocation");
      return {debitId:id(x.debit_id),creditId:id(x.credit_id),quantity,caseId:id(x.cancellation_case_id)};}),
    resolutionId:maybeId(d.resolution_id),resolution:d.resolution,reviewReference:maybeStr(d.review_reference),heldAtReleased:maybeTotal(d.held_at_released),
    resolvedAt:maybeStr(d.resolved_at),canDismiss:d.can_dismiss,canReplace:d.can_replace,canReverse:d.can_reverse,
    replacementAmountMinor:maybeTotal(d.replacement_amount_minor),replacementCurrency:maybeStr(d.replacement_currency),
    reversalId:maybeId(d.reversal_id),reversedAtCredit:maybeTotal(d.reversed_at_credit),unsettledAtCredit:maybeTotal(d.unsettled_at_credit)};
  if(result.provenance==="allocated"){
    if(!result.emissionId || result.issuedAt===null || result.remainingAt===null || result.remainingAt>result.issuedAt ||
      allocations.reduce((sum,a)=>sum+a.allocatedAt,0)!==result.issuedAt-result.remainingAt || result.heldAt>result.remainingAt)
      throw new Error("Inconsistent allocation evidence");
  } else if(result.remainingAt!==null || result.heldAt!==0 || allocations.length!==0 || result.returnedAllocations.length!==0 ||
    (result.provenance==="no_proven_emission" && (result.emissionId!==null || result.issuedAt!==null))) throw new Error("Unproven allocation");
  if(result.resolution===null ? (result.resolutionId!==null || result.reviewReference!==null || result.heldAtReleased!==null || result.resolvedAt!==null)
    : (!result.resolutionId || !result.reviewReference || result.heldAtReleased===null || !result.resolvedAt || result.heldAt!==0 || result.canDismiss || result.canReplace || result.canReverse))
    throw new Error("Inconsistent resolution evidence");
  if(result.resolution==="replacement_verified"){
    if(result.reason!=="payment_failure" || !result.replacementAmountMinor || !["CZK","EUR"].includes(result.replacementCurrency??""))
      throw new Error("Invalid replacement evidence");
  } else if(result.replacementAmountMinor!==null || result.replacementCurrency!==null) throw new Error("Unexpected replacement evidence");
  if(result.resolution==="remaining_reversed"){
    if(!result.reversalId || !result.reversedAtCredit || result.unsettledAtCredit===null || result.issuedAt===null ||
       result.reversedAtCredit+result.unsettledAtCredit!==result.issuedAt || result.remainingAt!==0 || result.heldAtReleased!==0 ||
       !result.allocations.some(a=>a.debitId===result.reversalId && a.source==="admin_adjustment" && a.allocatedAt===result.reversedAtCredit))
      throw new Error("Invalid reversal evidence");
  } else if(result.reversalId!==null || result.reversedAtCredit!==null || result.unsettledAtCredit!==null) throw new Error("Unexpected reversal evidence");
  return result;
}
export function normalizeCorrectionReviewReference(value:unknown):string|null {
  return typeof value==="string" && /^[A-Za-z0-9._:-]{8,100}$/.test(value.trim()) ? value.trim() : null;
}
export function parseCorrectionDismissal(value:unknown,caseId:string){
  const r=obj(value);
  if(r.ok!==true || r.code!=="dismissed_after_review" || r.case_id!==caseId || r.external_refund!=="not_performed")
    throw new Error("Resolution not confirmed");
  return {resolutionId:id(r.resolution_id),heldAtReleased:total(r.held_at_released)};
}

export function parseCorrectionSettlement(value:unknown,caseId:string,decision:"replacement_verified"|"remaining_reversed"){
  const r=obj(value);
  if(r.ok!==true || r.code!==decision || r.case_id!==caseId || r.external_refund!=="not_performed") throw new Error("Settlement not confirmed");
  const resolutionId=id(r.resolution_id);
  const heldAtReleased=total(r.held_at_released);
  if(decision==="replacement_verified"){
    if(!total(r.replacement_amount_minor) || !["CZK","EUR"].includes(String(r.replacement_currency))
      || r.reversal_id!==null || r.reversed_at_credit!==null || r.unsettled_at_credit!==null) throw new Error("Invalid replacement result");
  }else if(heldAtReleased!==0 || !id(r.reversal_id) || !total(r.reversed_at_credit) || !Number.isSafeInteger(total(r.unsettled_at_credit))
    || r.replacement_amount_minor!==null || r.replacement_currency!==null) throw new Error("Invalid reversal result");
  return {resolutionId,heldAtReleased};
}
