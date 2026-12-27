"use server";

import { sendIssuedDocument } from "@/lib/transactionalMailServer";
import { redirect } from "next/navigation";
import { requireAdmin } from "@/lib/guards";
import { cancelManualQrOrderAsAdmin, fulfillManualQrOrder, openManualQrCorrection } from "@/lib/manualQrAdmin";

function textField(form: FormData,key: string): string {
  const value=form.get(key);
  return typeof value==="string" ? value.trim() : "";
}

export async function fulfillManualQrPaymentAction(formData: FormData): Promise<void> {
  const profile=await requireAdmin();
  const orderId=textField(formData,"order_id");
  if (!orderId) redirect("/member/admin/payments?error=missing_order");
  const result=await fulfillManualQrOrder({
    orderId,adminUserId:profile.id,
    evidence:{reference:textField(formData,"bank_transaction_id"),amount:textField(formData,"received_amount"),
      currency:textField(formData,"received_currency"),attested:textField(formData,"verified")},
  });
  // Next redirect throws; keep it outside catch blocks. Never log raw evidence.
  if (!result.ok) redirect("/member/admin/payments?error="+encodeURIComponent(result.reason));
  await sendIssuedDocument(orderId.toLowerCase(),"payment_receipt");
  redirect("/member/admin/payments?success=fulfilled");
}

export async function cancelManualQrPaymentAction(formData: FormData): Promise<void> {
  const profile=await requireAdmin();
  const orderId=textField(formData,"order_id");
  if (!orderId) redirect("/member/admin/payments?error=missing_order");
  if (textField(formData,"unpaid_confirmed")!=="yes") redirect("/member/admin/payments?error=invalid_action");
  const result=await cancelManualQrOrderAsAdmin({orderId,adminUserId:profile.id});
  if (!result.ok) redirect("/member/admin/payments?error="+encodeURIComponent(result.reason));
  redirect("/member/admin/payments?success=cancelled");
}

export async function openManualQrCorrectionAction(formData:FormData):Promise<void> {
  const profile=await requireAdmin();
  const orderId=textField(formData,"order_id");
  if (!orderId) redirect("/member/admin/payments?error=missing_order");
  if (textField(formData,"correction_confirmed")!=="yes") redirect("/member/admin/payments?error=invalid_action");
  const result=await openManualQrCorrection({orderId,adminUserId:profile.id,reason:textField(formData,"correction_reason")});
  if (!result.ok) redirect("/member/admin/payments?error="+encodeURIComponent(result.reason));
  redirect("/member/admin/payments?status=all&success="+result.outcome);
}
