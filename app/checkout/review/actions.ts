"use server";

import { sendIssuedDocument } from "@/lib/transactionalMailServer";
import { redirect } from "next/navigation";
import { parseQrConfirmationFields, readQrSelectionField } from "@/lib/qrContractCheckout";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { confirmQrContractReview } from "@/lib/qrContractCheckoutServer";

export async function confirmReviewedQrOrder(formData: FormData): Promise<void> {
  const reviewId=readQrSelectionField(formData,"review_id");
  if (!isQrOrderId(reviewId)) redirect("/checkout/credits?error=invalid_review");
  const reviewPath=`/checkout/review?review=${encodeURIComponent(reviewId)}`;
  const input=parseQrConfirmationFields(formData);
  if (!input) redirect(reviewPath+"&error=invalid_confirmation");
  const result=await confirmQrContractReview(input);
  if (!result.ok && result.reason==="purchases_closed") redirect("/checkout/credits");
  if (result.ok) {
    await sendIssuedDocument(result.orderId,"contract_confirmation");
    redirect(`/checkout/qr?order=${encodeURIComponent(result.orderId)}`);
  }
  if (result.reason==="not_authenticated") redirect(`/login?error=register_required&next=${encodeURIComponent(reviewPath)}`);
  // Unknown confirmation results MUST preserve the review ID, never create
  // a fresh request key or encourage a second order before recovery.
  redirect(reviewPath+"&error="+encodeURIComponent(result.reason));
}

