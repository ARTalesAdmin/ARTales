"use server";

import { redirect } from "next/navigation";
import { prepareQrContractReview } from "@/lib/qrContractCheckoutServer";
import { readQrSelectionField } from "@/lib/qrContractCheckout";
import { normalizeQrRequestKey } from "@/lib/manualQrEconomicContract";

export async function createSupportOrder(formData: FormData): Promise<void> {
  const packageCode = readQrSelectionField(formData, "package_code");
  const billingCountry = readQrSelectionField(formData, "billing_country");
  const submissionKey = readQrSelectionField(formData, "submission_key");

  const result = await prepareQrContractReview({
    kind: "support",
    packageCode,
    billingCountry,
    submissionKey,
  });

  if (result.ok) {
    if (result.stage==="confirmed") redirect(`/checkout/qr?order=${encodeURIComponent(result.orderId)}`);
    redirect(`/checkout/review?review=${encodeURIComponent(result.review.review_id)}`);
  }

  if (result.reason === "not_authenticated") {
    redirect(`/login?error=register_required&next=${encodeURIComponent("/checkout/support")}`);
  }

  const retry=normalizeQrRequestKey(submissionKey);
  if (retry && result.reason==="unknown_result") {
    const q=new URLSearchParams({error:result.reason,retry,package:packageCode.toLowerCase(),country:billingCountry.toUpperCase()});
    redirect(`/checkout/support?${q.toString()}`);
  }
  redirect(`/checkout/support?error=${encodeURIComponent(result.reason)}`);
}

