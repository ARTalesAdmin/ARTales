// Pure QR adapter contract. Bank identifiers are attestations, not independently
// verified bank API data. No bank credentials or transaction details are stored.
import { createHash } from "node:crypto";

export function normalizeQrRequestKey(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const key=value.trim();
  return /^[A-Za-z0-9_-]{8,120}$/.test(key) ? key : null;
}

export function isQrOrderId(value: unknown): value is string {
  return typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
}

export function parseQrPaymentEvidence(input: { reference: unknown; amount: unknown; currency: unknown; attested: unknown }) {
  if (input.attested !== "yes" || typeof input.reference !== "string" || typeof input.amount !== "string" ||
      (input.currency !== "CZK" && input.currency !== "EUR")) return null;
  const reference=input.reference.trim();
  // Opaque identifier, not the variable symbol, bank account or a whole bank statement.
  if (!/^[A-Za-z0-9._:/-]{4,200}$/.test(reference)) return null;
  const amount=input.amount.trim();
  if (!/^\d{1,8}(?:[.,]\d{1,2})?$/.test(amount)) return null;
  const [whole,fraction=""] = amount.split(/[.,]/);
  const minor=BigInt(whole)*BigInt(100)+BigInt(fraction.padEnd(2,"0"));
  if (minor<=BigInt(0) || minor>BigInt(2147483647)) return null;
  // Stable across retries and orders. Current bootstrap has one receiving
  // account; account/provider namespace must be reviewed before its replacement.
  const paymentId="manual_qr_sha256:"+createHash("sha256").update("artales:manual-qr:payment:v1\0"+reference,"utf8").digest("hex");
  return { reference, paymentId, amountMinor:Number(minor), currency:input.currency };
}

const denialCodes = new Set([
  "invalid_checkout_terms","invalid_account","request_conflict","reconciliation_required",
  "reference_unavailable","invalid_payment_evidence","invalid_actor","order_not_found",
  "order_changed","payment_terms_mismatch","payment_identity_conflict","invalid_order_state",
  "invalid_order_items","invalid_order_terms","invalid_credit_terms","invalid_action","not_pending",
  "invalid_correction_reason","correction_reason_conflict","withdrawal_case_exists","withdrawal_case_required",
]);
type Failure = { ok: false; reason: string };
function resultObject(raw: unknown): Record<string,unknown> | null {
  return raw && typeof raw==="object" && !Array.isArray(raw) ? raw as Record<string,unknown> : null;
}
function failure(raw: Record<string,unknown> | null): Failure {
  return {ok:false,reason:raw?.ok===false && typeof raw.code==="string" && denialCodes.has(raw.code) ? raw.code : "unknown_result"};
}
export function parseQrCheckoutResult(raw: unknown): Failure | {ok:true;orderId:string;reused:boolean} {
  const r=resultObject(raw);
  if (r?.ok===true && r.code==="order_created" && isQrOrderId(r.order_id) && typeof r.reused==="boolean") {
    return {ok:true,orderId:r.order_id,reused:r.reused};
  }
  return failure(r);
}
export function parseQrPendingResult(raw: unknown, action: "user_report"|"user_cancel"|"admin_cancel_pending"): Failure | {ok:true} {
  const r=resultObject(raw);
  if (r?.ok===true && r.code===(action==="user_report"?"payment_reported":"cancelled")) return {ok:true};
  return failure(r);
}
export function parseQrFulfillmentResult(raw:unknown, orderId:string): Failure | {ok:true;emissionId:string|null;issuedAt:number} {
  const r=resultObject(raw);
  if (r?.ok===true && r.code==="fulfilled" && r.order_id===orderId && typeof r.issued_at_credit==="number" &&
      Number.isSafeInteger(r.issued_at_credit) && r.issued_at_credit>=0 &&
      (r.issued_at_credit===0 ? r.emission_id===null : isQrOrderId(r.emission_id))) {
    return {ok:true,emissionId:r.emission_id as string|null,issuedAt:r.issued_at_credit};
  }
  return failure(r);
}

// After an unknown checkout result, only the matching package/country reuses
// the previous key. A fresh key is not a retry of the original request.
export function qrRetrySelection(input: { package?: unknown; country?: unknown; retry?: unknown }) {
  if (typeof input.package!=="string" || !/^[a-z0-9_]{1,80}$/.test(input.package) ||
      typeof input.country!=="string" || !/^[A-Z]{2}$/.test(input.country)) return null;
  const key=normalizeQrRequestKey(input.retry);
  return key ? {packageCode:input.package,country:input.country,key} : null;
}

export const correctionReasons=["fraud","customer_withdrawal","payment_failure","admin_error"] as const;
export type CorrectionReason=typeof correctionReasons[number];
export function isCorrectionReason(value:unknown):value is CorrectionReason {
  return typeof value==="string" && correctionReasons.some(reason=>reason===value);
}
const reviewReasons=["withdrawal_policy_review","replacement_payment_or_unwind_review","unproven_payment_or_fulfillment","no_at_emission_to_reverse","unproven_emission","allocation_or_consumption_review"] as const;
type ReviewReason=typeof reviewReasons[number];
export type CorrectionOutcome={
  caseId:string; orderId:string; outcome:"internal_corrected"|"review_required";
  reviewReason:ReviewReason|null; emissionId:string|null; reversalId:string|null; reversedAt:number;
};
export type CorrectionCase=CorrectionOutcome & { reason:CorrectionReason; createdAt:string };

export function parseQrCorrectionResult(raw:unknown,orderId:string):Failure|({ok:true}&CorrectionOutcome) {
  const r=resultObject(raw);
  if (!r || r.ok!==true) return failure(r);
  if (r.order_id!==orderId || !isQrOrderId(orderId) || !isQrOrderId(r.case_id) ||
      r.external_refund!=="not_performed" || typeof r.reversed_at_credit!=="number" ||
      !Number.isSafeInteger(r.reversed_at_credit) || r.reversed_at_credit<0 ||
      !(r.emission_id===null || isQrOrderId(r.emission_id))) return failure(null);
  if (r.code==="internal_corrected" && r.review_reason===null && isQrOrderId(r.emission_id) &&
      isQrOrderId(r.reversal_id) && r.reversed_at_credit>0) {
    return {ok:true,caseId:r.case_id,orderId,outcome:r.code,reviewReason:null,emissionId:r.emission_id,reversalId:r.reversal_id,reversedAt:r.reversed_at_credit};
  }
  if (r.code==="review_required" && reviewReasons.some(reason=>reason===r.review_reason) &&
      r.reversal_id===null && r.reversed_at_credit===0) {
    return {ok:true,caseId:r.case_id,orderId,outcome:r.code,reviewReason:r.review_reason as ReviewReason,
      emissionId:r.emission_id as string|null,reversalId:null,reversedAt:0};
  }
  return failure(null);
}
export function parseCorrectionCase(raw:unknown):CorrectionCase|null {
  const r=resultObject(raw);
  if (!r || !isQrOrderId(r.order_id) || !isCorrectionReason(r.reason) ||
      typeof r.created_at!=="string" || !Number.isFinite(Date.parse(r.created_at))) return null;
  const parsed=parseQrCorrectionResult({ok:true,code:r.outcome,case_id:r.id,order_id:r.order_id,
    review_reason:r.review_reason,emission_id:r.emission_id,reversal_id:r.reversal_id,
    reversed_at_credit:r.reversed_at_credit,external_refund:"not_performed"},r.order_id);
  if (!parsed.ok) return null;
  return {caseId:parsed.caseId,orderId:parsed.orderId,outcome:parsed.outcome,reviewReason:parsed.reviewReason,
    emissionId:parsed.emissionId,reversalId:parsed.reversalId,reversedAt:parsed.reversedAt,reason:r.reason,createdAt:r.created_at};
}
