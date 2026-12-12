"use server";
import { redirect } from "next/navigation";
import { requireAdmin } from "@/lib/guards";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { dismissCorrection, settleCorrection } from "@/lib/correctionEconomicServer";

export async function dismissCorrectionAction(formData:FormData):Promise<void>{
  const actor=await requireAdmin();
  const caseId=formData.get("case_id");
  if(!isQrOrderId(caseId)) redirect("/member/admin/payments?error=invalid_action");
  const href=`/member/admin/payments/corrections/${caseId}`;
  if(formData.get("review_attested")!=="yes") redirect(href+"?error=invalid_action");
  try{
    await dismissCorrection(caseId,actor.id,formData.get("review_reference"));
  }catch{
    redirect(href+"?error=resolution_unconfirmed");
  }
  redirect(href+"?success=dismissed");
}

export async function settleCorrectionAction(formData:FormData):Promise<void>{
  const actor=await requireAdmin();
  const caseId=formData.get("case_id");
  if(!isQrOrderId(caseId)) redirect("/member/admin/payments?error=invalid_action");
  const href=`/member/admin/payments/corrections/${caseId}`;
  const decision=formData.get("decision");
  if(formData.get("settlement_attested")!=="yes" || (decision!=="replacement_verified" && decision!=="remaining_reversed"))
    redirect(href+"?error=invalid_action");
  try{
    await settleCorrection({caseId,actorId:actor.id,decision,reference:formData.get("review_reference"),
      evidence:decision==="replacement_verified"?{reference:formData.get("bank_transaction_id"),amount:formData.get("received_amount"),
        currency:formData.get("received_currency"),attested:formData.get("settlement_attested")}:undefined});
  }catch{
    redirect(href+"?error=resolution_unconfirmed");
  }
  redirect(href+"?success="+decision);
}
