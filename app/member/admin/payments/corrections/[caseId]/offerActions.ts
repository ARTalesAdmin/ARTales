"use server";
import {redirect} from "next/navigation";
import {requireAdmin} from "@/lib/guards";
import {isInboxId} from "@/lib/inboxContract";
import {publishAdminOffer} from "@/lib/reconciliationServer";
export async function publishOfferAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),reference=formData.get("review_ref");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_offer");
 try{await publishAdminOffer(caseId,reference.trim());}catch{redirect(href+"?error=offer_unconfirmed");}
 redirect(href+"?success=offer_published");
}
