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
