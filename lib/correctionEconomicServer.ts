import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { parseCorrectionDossier, parseCorrectionDismissal, normalizeCorrectionReviewReference } from "@/lib/correctionEconomicContract";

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
