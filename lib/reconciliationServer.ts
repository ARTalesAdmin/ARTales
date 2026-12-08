import "server-only";
import {createAdminClient} from "@/lib/supabase/admin";
import {requireAccountProfile} from "@/lib/account";
import {requireAdmin} from "@/lib/guards";
import {parseOwnOffers,parseAdminOffer,parsePublishedOffer,parseChoiceResult,type Choice} from "@/lib/reconciliationContract";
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
