import "server-only";
import {createAdminClient} from "@/lib/supabase/admin";
import {requireAccountProfile} from "@/lib/account";
import {requireAdmin} from "@/lib/guards";
import {parseQrPaymentEvidence} from "@/lib/manualQrEconomicContract";
import {readCorrectionDossier} from "@/lib/correctionEconomicServer";
import {isInboxId} from "@/lib/inboxContract";
import {parseOwnOffers,parseAdminOffer,parsePublishedOffer,parseChoiceResult,parseConfirmedPayment,parseConfirmedCredit,parseReconciliationDependencies,type Choice} from "@/lib/reconciliationContract";
// Identity is always derived here from the authenticated server session,
// never a form-supplied user or admin UUID.
export async function readOwnOffers(offset:number){
 const profile=await requireAccountProfile();
 const {data,error}=await createAdminClient().rpc("artales_read_own_reconciliation",{p_user_id:profile.id,p_offset:offset});
 if(error)throw new Error("Offers unavailable");return parseOwnOffers(data);
}
export async function recordOwnChoice(offerId:string,choice:Choice){
 const profile=await requireAccountProfile();
 const {data,error}=await createAdminClient().rpc("artales_choose_reconciliation",{p_user_id:profile.id,p_offer_id:offerId,p_choice:choice});
 if(error)throw new Error("Choice not confirmed");return parseChoiceResult(data,offerId,choice);
}
export async function readAdminOffer(caseId:string){
 const actor=await requireAdmin();
 const {data,error}=await createAdminClient().rpc("artales_read_admin_reconciliation",{p_actor_id:actor.id,p_case_id:caseId});
 if(error)throw new Error("Offer unavailable");return parseAdminOffer(data,caseId);
}
export async function publishAdminOffer(caseId:string,reference:string){
 const actor=await requireAdmin();
 const {data,error}=await createAdminClient().rpc("artales_publish_reconciliation_offer",{p_actor_id:actor.id,p_case_id:caseId,p_review_ref:reference});
 if(error)throw new Error("Offer not confirmed");return parsePublishedOffer(data);
}

export async function confirmAdminReconciliationPayment(params:{caseId:string;offerId:string;reference:string;evidence:Parameters<typeof parseQrPaymentEvidence>[0]}){
 const actor=await requireAdmin();
 if(!isInboxId(params.caseId)||!isInboxId(params.offerId)||!/^[A-Za-z0-9._:-]{8,100}$/.test(params.reference))throw new Error("Invalid payment reference");
 const evidence=parseQrPaymentEvidence(params.evidence);
 if(!evidence)throw new Error("Invalid payment evidence");
 const d=await readCorrectionDossier(params.caseId,actor.id);
 const client=createAdminClient();
 const {data:order,error:orderError}=await client.from("orders").select("metadata").eq("id",d.orderId).eq("provider","manual_qr").maybeSingle();
 if(orderError||!order||evidence.reference===order.metadata?.manual_qr_reference||evidence.reference.toLowerCase()===d.orderId.toLowerCase())throw new Error("Invalid payment identity");
 const {data,error}=await client.rpc("artales_confirm_reconciliation_payment",{p_actor_id:actor.id,p_case_id:params.caseId,
   p_offer_id:params.offerId,p_review_ref:params.reference,p_payment_id:evidence.paymentId,p_amount_minor:evidence.amountMinor,p_currency:evidence.currency});
 if(error)throw new Error("Payment not confirmed");
 return parseConfirmedPayment(data,params.caseId,params.offerId);
}

export async function confirmAdminReconciliationCredit(caseId:string,offerId:string,reference:string){
 const actor=await requireAdmin();
 if(!isInboxId(caseId)||!isInboxId(offerId)||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference))throw new Error("Invalid settlement reference");
 const {data,error}=await createAdminClient().rpc("artales_confirm_reconciliation_credit",{p_actor_id:actor.id,p_case_id:caseId,p_offer_id:offerId,p_review_ref:reference});
 if(error)throw new Error("Credit settlement not confirmed");
 return parseConfirmedCredit(data,caseId,offerId);
}
export async function readReconciliationDependencies(caseId:string){
 const actor=await requireAdmin();
 if(!isInboxId(caseId))throw new Error("Invalid case");
 const {data,error}=await createAdminClient().rpc("artales_read_reconciliation_dependencies",{p_actor_id:actor.id,p_case_id:caseId});
 if(error)throw new Error("Funding links unavailable");
 return parseReconciliationDependencies(data,caseId);
}
