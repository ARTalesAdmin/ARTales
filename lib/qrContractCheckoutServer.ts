import "server-only";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { isProfileComplete } from "@/lib/profileValidation";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId, normalizeQrRequestKey } from "@/lib/manualQrEconomicContract";
import { MANUAL_QR_PURCHASES_OPEN, getManualQrPaymentConfig, resolveQrContractOffer } from "@/lib/manualQrPayments";
import { parseQrReviewOutcome, parseQrConfirmationOutcome, sameQrContractOffer,
  type QrReviewOutcome, type QrCheckoutConfirmed, type QrCheckoutFailure } from "@/lib/qrContractCheckout";

async function activeAccount() {
  const profile=await getCurrentProfile();
  return profile && isActiveProfile(profile) && isProfileComplete(profile)?profile:null;
}
async function readForActor(actorId: string,reviewId: string): Promise<QrReviewOutcome> {
  try {
    const {data,error}=await createAdminClient().rpc("artales_read_own_qr_contract_review",{
      p_user_id:actorId,p_review_id:reviewId,
    });
    return error?{ok:false,reason:"unknown_result"}:parseQrReviewOutcome(data,{reviewId});
  } catch {
    return {ok:false,reason:"unknown_result"};
  }
}
export async function prepareQrContractReview(params: {
  kind: "credit_topup" | "support"; packageCode: string; billingCountry: string; submissionKey: string;
}): Promise<QrReviewOutcome> {
  if (!MANUAL_QR_PURCHASES_OPEN) return {ok:false,reason:"purchases_closed"};
  const actor=await activeAccount();
  if (!actor) return {ok:false,reason:"not_authenticated"};
  const requestKey=normalizeQrRequestKey(params.submissionKey);
  if (!requestKey) return {ok:false,reason:"invalid_request_key"};
  const locale=resolveProfileLocale(actor,await getCookieLocale());
  if (!getManualQrPaymentConfig(locale).isConfigured) return {ok:false,reason:"payment_unavailable"};
  const resolved=resolveQrContractOffer({...params,locale});
  if (!resolved.ok) return resolved;
  try {
    const {data,error}=await createAdminClient().rpc("artales_prepare_qr_contract_review",{
      p_user_id:actor.id,p_request_key:requestKey,p_locale:locale,p_offer:resolved.offer,
    });
    return error?{ok:false,reason:"unknown_result"}:parseQrReviewOutcome(data,{offer:resolved.offer,locale,requestKey});
  } catch {
    return {ok:false,reason:"unknown_result"};
  }
}
export async function readQrContractReview(reviewId: string): Promise<QrReviewOutcome> {
  if (!MANUAL_QR_PURCHASES_OPEN) return {ok:false,reason:"purchases_closed"};
  if (!isQrOrderId(reviewId)) return {ok:false,reason:"review_unavailable"};
  const actor=await activeAccount();
  return actor?readForActor(actor.id,reviewId):{ok:false,reason:"not_authenticated"};
}
export async function confirmQrContractReview(input: {
  reviewId: string; reviewDigest: string; termsAccepted: true; bindingConfirmed: true;
}): Promise<QrCheckoutConfirmed | QrCheckoutFailure> {
  if (!MANUAL_QR_PURCHASES_OPEN) return {ok:false,reason:"purchases_closed"};
  if (!isQrOrderId(input.reviewId) || !/^[a-f0-9]{64}$/.test(input.reviewDigest) ||
      input.termsAccepted!==true || input.bindingConfirmed!==true) return {ok:false,reason:"invalid_confirmation"};
  const actor=await activeAccount();
  if (!actor) return {ok:false,reason:"not_authenticated"};
  const read=await readForActor(actor.id,input.reviewId);
  if (!read.ok) return read;
  if (read.stage==="confirmed") {
    if(read.reviewDigest!==input.reviewDigest)return {ok:false,reason:"stale_review"};
    return read;
  }
  const review=read.review;
  if (review.review_digest!==input.reviewDigest) return {ok:false,reason:"stale_review"};
  // Recompute from the trusted pricebook and current FX. The stored review's
  // locale, package and country are used, not hidden customer amount fields.
  if (!getManualQrPaymentConfig(review.locale).isConfigured) return {ok:false,reason:"payment_unavailable"};
  const resolved=resolveQrContractOffer({kind:review.offer.kind,packageCode:review.offer.package_code,
    billingCountry:review.offer.country,locale:review.locale});
  if (!resolved.ok || !sameQrContractOffer(resolved.offer,review.offer)) return {ok:false,reason:"stale_review"};
  try {
    const {data,error}=await createAdminClient().rpc("artales_confirm_qr_contract_review",{
      p_user_id:actor.id,p_review_id:review.review_id,p_review_digest:input.reviewDigest,
      p_current_offer:resolved.offer,p_terms_accepted:true,p_binding_confirmed:true,
    });
    if(error)return {ok:false,reason:"unknown_result"};
    return parseQrConfirmationOutcome(data,{reviewId:input.reviewId,reviewDigest:input.reviewDigest});
  } catch {
    return {ok:false,reason:"unknown_result"};
  }
}

