import { createHash } from "node:crypto";
import type { MerchantProfile } from "./merchantProfile";

export function hashQrDocument(content: string): string {
  return createHash("sha256").update(content, "utf8").digest("hex");
}
import { isQrOrderId } from "./manualQrEconomicContract";

export type QrContractLocale = "cs" | "en";
export type QrContractOffer = {
  kind: "credit_topup" | "support";
  package_code: string;
  country: string;
  rail: "cz_domestic_qr" | "sepa_qr";
  currency: "CZK" | "EUR";
  amount_cents: number;
  base_eur_cents: number;
  credit_amount: number | null;
  title: string;
};
type Seller = MerchantProfile;
type DocumentCopy = Readonly<{ id: string; sha256: string; content: string }>;
export type QrContractReview = Readonly<{
  review_id: string; review_digest: string; locale: QrContractLocale;
  prepared_at: string; expires_at: string; offer: QrContractOffer;
  merchant: Seller; terms: DocumentCopy; consumer_rights: DocumentCopy;
  terms_action_text: string; binding_action_text: string; early_supply: "not_requested";
}>;
export type QrCheckoutFailure = { ok: false; reason: string };
export type QrCheckoutConfirmed = { ok: true; stage: "confirmed"; orderId: string; reviewId: string; reviewDigest: string };
export type QrReviewOutcome = QrCheckoutFailure | QrCheckoutConfirmed |
  { ok: true; stage: "review"; review: QrContractReview };

const digest = /^[a-f0-9]{64}$/;
const version = /^[a-z0-9][a-z0-9-]{2,100}$/;
const offerKeys = ["kind","package_code","country","rail","currency","amount_cents","base_eur_cents","credit_amount","title"] as const;
const sellerKeys = ["id","brand","legalName","legalForm","registrationNumber","street","postalCode","city","countryCode","email","phone"] as const;
const denials = new Set(["invalid_review","invalid_account","request_conflict","stale_review","historical_evidence_unavailable",
  "documents_unavailable","invalid_confirmation","review_unavailable","invalid_checkout_terms","reference_unavailable",
  "reconciliation_required","invalid_package","unsupported_country","invalid_request_key"]);
function object(value: unknown): Record<string, unknown> | null {
  return typeof value === "object" && value !== null && !Array.isArray(value) ? value as Record<string, unknown> : null;
}
function exactKeys(value: Record<string,unknown>, keys: readonly string[]): boolean {
  return Object.keys(value).length===keys.length && keys.every(k=>Object.prototype.hasOwnProperty.call(value,k));
}
function nonempty(value: unknown, max=1000): value is string {
  return typeof value==="string" && value.trim().length>0 && value.length<=max;
}
function minor(value: unknown): value is number {
  return typeof value==="number" && Number.isSafeInteger(value) && value>0 && value<=2147483647;
}
function date(value: unknown): value is string {
  return typeof value==="string" && value.length<=40 && Number.isFinite(Date.parse(value));
}
function isDigest(value: unknown): value is string {
  return typeof value==="string" && digest.test(value);
}
export function parseQrContractOffer(raw: unknown): QrContractOffer | null {
  const r=object(raw);
  if (!r || !exactKeys(r,offerKeys) || (r.kind!=="credit_topup" && r.kind!=="support") ||
      typeof r.package_code!=="string" || !/^[a-z0-9_]{1,80}$/.test(r.package_code) ||
      typeof r.country!=="string" || !/^[A-Z]{2}$/.test(r.country) ||
      !minor(r.amount_cents) || !minor(r.base_eur_cents) || !nonempty(r.title,200) ||
      (r.kind==="credit_topup" ? !minor(r.credit_amount) : r.credit_amount!==null) ||
      (r.country==="CZ" ? r.currency!=="CZK" || r.rail!=="cz_domestic_qr" :
        r.currency!=="EUR" || r.rail!=="sepa_qr" || r.amount_cents!==r.base_eur_cents)) return null;
  return r as QrContractOffer;
}
export function sameQrContractOffer(left: QrContractOffer, right: QrContractOffer): boolean {
  return offerKeys.every(k=>left[k]===right[k]);
}
function parseSeller(raw: unknown): Seller | null {
  const r=object(raw);
  if (!r || !exactKeys(r,sellerKeys) || !sellerKeys.every(k=>nonempty(r[k])) ||
      !version.test(String(r.id)) || r.countryCode!=="CZ" ||
      (r.legalForm!=="sole-trader" && r.legalForm!=="company")) return null;
  return r as unknown as Seller;
}
function parseDocument(raw: unknown,locale: QrContractLocale): DocumentCopy | null {
  const r=object(raw);
  if (!r || !exactKeys(r,["id","sha256","content"]) || typeof r.id!=="string" ||
      !r.id.endsWith(":"+locale) || !version.test(r.id.slice(0,-3)) || /(?:^|-)draft(?:-|:|$)/.test(r.id) ||
      !isDigest(r.sha256) || !nonempty(r.content,250000) || hashQrDocument(r.content)!==r.sha256) return null;
  return {id:r.id,sha256:r.sha256,content:r.content};
}
export function parseQrContractReview(raw: unknown): QrContractReview | null {
  const r=object(raw);
  if (!r || !isQrOrderId(r.review_id) || !isDigest(r.review_digest) || (r.locale!=="cs" && r.locale!=="en") ||
      !date(r.prepared_at) || !date(r.expires_at) ||
      Date.parse(r.expires_at)-Date.parse(r.prepared_at)!==30*60*1000 ||
      r.early_supply!=="not_requested") return null;
  const termsActionText=r.locale==="cs"?"Souhlasím s uvedenými obchodními podmínkami.":"I agree to the stated terms of sale.";
  const bindingActionText=r.locale==="cs"?"Objednávka zavazující k platbě":"Order with obligation to pay";
  if (r.terms_action_text!==termsActionText || r.binding_action_text!==bindingActionText) return null;
  const offer=parseQrContractOffer(r.offer), merchant=parseSeller(r.merchant);
  const terms=parseDocument(r.terms,r.locale),consumer_rights=parseDocument(r.consumer_rights,r.locale);
  if (!offer || !merchant || !terms || !consumer_rights || terms.id===consumer_rights.id) return null;
  return {review_id:r.review_id,review_digest:r.review_digest,locale:r.locale,
    prepared_at:r.prepared_at,expires_at:r.expires_at,offer,merchant,terms,consumer_rights,
    terms_action_text:termsActionText,binding_action_text:bindingActionText,early_supply:"not_requested"};
}
function failure(raw: Record<string,unknown> | null): QrCheckoutFailure {
  return {ok:false,reason:raw?.ok===false && typeof raw.code==="string" && denials.has(raw.code)?raw.code:"unknown_result"};
}
export function parseQrReviewOutcome(raw: unknown, expected: { offer: QrContractOffer; locale: QrContractLocale; requestKey: string } | { reviewId: string }): QrReviewOutcome {
  const r=object(raw);
  if (r?.ok===true && r.code==="review_prepared") {
    const review=parseQrContractReview(r.review);
    if (review && ("offer" in expected
        ? review.locale===expected.locale && sameQrContractOffer(review.offer,expected.offer)
        : review.review_id===expected.reviewId)) return {ok:true,stage:"review",review};
    return failure(null);
  }
  // Recovery must return the actual review, digest and evidence ID, not just an arbitrary order ID.
  if (r?.ok===true && r.code==="order_confirmed") {
    const confirmed=parseQrConfirmationOutcome(r, "reviewId" in expected ? {reviewId:expected.reviewId} : undefined);
    if (!confirmed.ok) return confirmed;
    if ("reviewId" in expected) return confirmed;
    const offer=parseQrContractOffer(r.offer);
    // A confirmed retry may see a changed FX rate, pricebook title, or profile locale.
    // Recover only the same DB-bound request and selection; never create a fresh order.
    if (offer && (r.locale==="cs" || r.locale==="en") && r.request_key===expected.requestKey &&
        offer.kind===expected.offer.kind && offer.package_code===expected.offer.package_code && offer.country===expected.offer.country) return confirmed;
  }
  return failure(r);
}
export function parseQrConfirmationOutcome(raw: unknown, expected?: {reviewId: string; reviewDigest?: string}): QrCheckoutConfirmed | QrCheckoutFailure {
  const r=object(raw);
  if (r?.ok===true && r.code==="order_confirmed" && isQrOrderId(r.review_id) && isDigest(r.review_digest) &&
      isQrOrderId(r.order_id) && isQrOrderId(r.evidence_id) && date(r.confirmed_at) &&
      (!expected || (r.review_id===expected.reviewId && (!expected.reviewDigest || r.review_digest===expected.reviewDigest))))
    return {ok:true,stage:"confirmed",orderId:r.order_id,reviewId:r.review_id,reviewDigest:r.review_digest};
  return failure(r);
}
export function parseQrConfirmationFields(data: FormData) {
  function one(name: string) {
    const values=data.getAll(name);
    return values.length===1 && typeof values[0]==="string"?values[0]:null;
  }
  const reviewId=one("review_id"), reviewDigest=one("review_digest");
  if (!isQrOrderId(reviewId) || !isDigest(reviewDigest) || one("terms_accepted")!=="yes" || one("binding_action")!=="confirm") return null;
  // Amount, country, seller, actor, documents and early-supply fields are
  // intentionally not part of this form boundary.
  return {reviewId,reviewDigest,termsAccepted:true as const,bindingConfirmed:true as const};
}
export function readQrSelectionField(data: FormData, key: string): string {
  const values=data.getAll(key);
  return values.length===1 && typeof values[0]==="string" && values[0].length<=120?values[0].trim():"";
}

