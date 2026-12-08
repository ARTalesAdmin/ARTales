"use server";

import { redirect } from "next/navigation";
import { createManualQrOrder } from "@/lib/manualQrPayments";
import { normalizeQrRequestKey } from "@/lib/manualQrEconomicContract";

function formValue(formData: FormData, key: string) {
  return String(formData.get(key) ?? "").trim();
}

export async function createSupportOrder(formData: FormData): Promise<void> {
  const packageCode = formValue(formData, "package_code");
  const billingCountry = formValue(formData, "billing_country");
  const submissionKey = formValue(formData, "submission_key");

  const result = await createManualQrOrder({
    kind: "support",
    packageCode,
    billingCountry,
    submissionKey,
  });

  if (result.ok) {
    redirect(`/checkout/qr?order=${encodeURIComponent(result.orderId)}`);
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
