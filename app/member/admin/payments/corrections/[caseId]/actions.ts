"use server";
import { redirect } from "next/navigation";
import { requireAdmin } from "@/lib/guards";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { dismissCorrection } from "@/lib/correctionEconomicServer";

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
