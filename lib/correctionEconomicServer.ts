import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId, parseQrPaymentEvidence } from "@/lib/manualQrEconomicContract";
import { parseCorrectionDossier, parseCorrectionDismissal, normalizeCorrectionReviewReference, parseCorrectionSettlement } from "@/lib/correctionEconomicContract";

export async function readCorrectionDossier(caseId:string,actorId:string){
  if(!isQrOrderId(caseId)) throw new Error("Invalid correction case");
  const {data,error}=await createAdminClient().rpc("artales_read_economic_correction",{p_case_id:caseId,p_actor_id:actorId});
  if(error) throw new Error("Correction dossier unavailable");
  return parseCorrectionDossier(data,caseId);
}
export async function dismissCorrection(caseId:string,actorId:string,reference:unknown){
  const reviewReference=normalizeCorrectionReviewReference(reference);
  if(!isQrOrderId(caseId)||!reviewReference) throw new Error("Invalid resolution reference");
  const {data,error}=await createAdminClient().rpc("artales_dismiss_economic_correction",
    {p_case_id:caseId,p_actor_id:actorId,p_review_reference:reviewReference});
  if(error) throw new Error("Resolution outcome not confirmed");
  return parseCorrectionDismissal(data,caseId);
}

export async function settleCorrection(params:{caseId:string;actorId:string;decision:"replacement_verified"|"remaining_reversed";reference:unknown;
  evidence?:Parameters<typeof parseQrPaymentEvidence>[0]}){
  const reviewReference=normalizeCorrectionReviewReference(params.reference);
  if(!isQrOrderId(params.caseId)||!reviewReference) throw new Error("Invalid review");
  const evidence=params.evidence ? parseQrPaymentEvidence(params.evidence) : null;
  const client=createAdminClient();
  if(params.decision==="replacement_verified"){
    if(!evidence) throw new Error("Invalid replacement evidence");
    const dossier=await readCorrectionDossier(params.caseId,params.actorId);
    const {data:order,error}=await client.from("orders").select("metadata").eq("id",dossier.orderId).eq("provider","manual_qr").maybeSingle();
    if(error||!order||evidence.reference===order.metadata?.manual_qr_reference||evidence.reference.toLowerCase()===dossier.orderId.toLowerCase())
      throw new Error("Invalid payment identity");
  }else if(params.evidence) throw new Error("Unexpected payment evidence");
  const {data,error}=await client.rpc("artales_settle_economic_correction",{
    p_case_id:params.caseId,p_actor_id:params.actorId,p_decision:params.decision,p_review_reference:reviewReference,
    p_payment_id:evidence?.paymentId??null,p_amount_minor:evidence?.amountMinor??null,p_currency:evidence?.currency??null,
  });
  if(error) throw new Error("Settlement outcome not confirmed");
  return parseCorrectionSettlement(data,params.caseId,params.decision);
}
