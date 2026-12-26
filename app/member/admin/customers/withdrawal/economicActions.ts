"use server";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { isInboxId } from "@/lib/inboxContract";
import { redirect } from "next/navigation";

function field(form:FormData,key:string){const v=form.getAll(key);return v.length===1&&typeof v[0]==="string"?v[0].trim():"";}
export async function withdrawalEconomicAction(form:FormData):Promise<void>{
  const actor=await requireAdmin(),user=field(form,"user_id"),caseId=field(form,"case_id"),kind=field(form,"kind");
  if(!isInboxId(user)||!isInboxId(caseId)) redirect("/member/admin/customers/cases");
  const path=`/member/admin/customers/${user}/cases/${caseId}`;
  if(field(form,"attested")!=="yes")redirect(path+"?economic=invalid#withdrawal-economics");
  const db=createAdminClient();
  if(kind==="reserve"){
    const {data,error}=await db.rpc("artales_reserve_withdrawal_manually",{p_actor:actor.id,p_case:caseId,p_attested:true});
    redirect(path+"?economic="+(!error&&["registered","already_registered","other_case","review_only"].includes(data)?data:"unconfirmed")+"#withdrawal-economics");
  }
  const request=field(form,"request_id"),revision=Number(field(form,"revision")),note=field(form,"note"),entitlement=field(form,"entitlement_id"),funding=field(form,"funding_id"),ledger=field(form,"funding_ledger");
  if(!isInboxId(request)||!field(form,"revision")||!Number.isInteger(revision)||revision<0||!note||note.length>2000||!["release","reverse","revoke"].includes(kind)||
    (kind==="revoke"?(!isInboxId(entitlement)||!isInboxId(funding)||!["at","member"].includes(ledger)):!!(entitlement||funding||ledger)))redirect(path+"?economic=invalid#withdrawal-economics");
  const {data,error}=await db.rpc("artales_decide_withdrawal",{p_actor:actor.id,p_case:caseId,p_request:request,p_revision:revision,p_kind:kind,p_entitlement:entitlement||null,p_funding:funding||null,p_ledger:ledger||null,p_note:note,p_attested:true});
  const knownDenial=["stale_case","right_not_proven","no_active_hold","request_conflict","reservation_changed"];
  const feedback=!error&&data===request?"saved":error&&knownDenial.includes(error.message)?error.message:"unconfirmed";
  redirect(path+"?economic="+feedback+"#withdrawal-economics");
}
