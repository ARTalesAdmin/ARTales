"use server";
import {redirect} from "next/navigation";
import {requireAdmin} from "@/lib/guards";
import {isInboxId} from "@/lib/inboxContract";
import {publishAdminOffer,confirmAdminReconciliationPayment,confirmAdminReconciliationCredit,changeCaseMembership,confirmAdminBookUnwind,confirmAdminMembershipUnwind,confirmAdminElapsedLoss} from "@/lib/reconciliationServer";
export async function publishOfferAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),reference=formData.get("review_ref");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_offer");
 try{await publishAdminOffer(caseId,reference.trim());}catch{redirect(href+"?error=offer_unconfirmed");}
 redirect(href+"?success=offer_published");
}

export async function confirmReconciliationPaymentAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),offerId=formData.get("offer_id"),reference=formData.get("review_ref");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(!isInboxId(offerId)||typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_payment");
 try{await confirmAdminReconciliationPayment({caseId,offerId,reference:reference.trim(),evidence:{reference:formData.get("bank_transaction_id"),
  amount:formData.get("received_amount"),currency:formData.get("received_currency"),attested:formData.get("confirmed")}});}
 catch{redirect(href+"?error=payment_unconfirmed");}
 redirect(href+"?success=payment_confirmed");
}

export async function confirmReconciliationCreditAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),offerId=formData.get("offer_id"),reference=formData.get("review_ref");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(!isInboxId(offerId)||typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_credit");
 try{await confirmAdminReconciliationCredit(caseId,offerId,reference.trim());}catch{redirect(href+"?error=credit_unconfirmed");}
 redirect(href+"?success=credit_confirmed");
}

export async function changeMembershipPauseAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),targetId=formData.get("target_id"),reference=formData.get("review_ref"),kind=formData.get("kind");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(!isInboxId(targetId)||(kind!=="pause"&&kind!=="resume")||typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_membership");
 try{await changeCaseMembership({caseId,targetId,kind,reference:reference.trim()});}catch{redirect(href+"?error=membership_unconfirmed");}
 redirect(href+"?success=membership_"+kind);
}

export async function confirmBookUnwindAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),offerId=formData.get("offer_id"),reference=formData.get("review_ref");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(!isInboxId(offerId)||typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_unwind");
 try{await confirmAdminBookUnwind(caseId,offerId,reference.trim());}catch{redirect(href+"?error=unwind_unconfirmed");}
 redirect(href+"?success=books_cancelled");
}

export async function confirmMembershipUnwindAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),offerId=formData.get("offer_id"),reference=formData.get("review_ref");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(!isInboxId(offerId)||typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes")redirect(href+"?error=invalid_unwind");
 try{await confirmAdminMembershipUnwind(caseId,offerId,reference.trim());}catch{redirect(href+"?error=unwind_unconfirmed");}
 redirect(href+"?success=membership_cancelled");
}

export async function confirmElapsedLossAction(formData:FormData):Promise<void>{
 await requireAdmin();const caseId=formData.get("case_id"),reference=formData.get("review_ref"),digest=formData.get("review_digest");
 if(!isInboxId(caseId))redirect("/member/admin/payments");
 const href=`/member/admin/payments/corrections/${caseId}`;
 if(typeof reference!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference.trim())||formData.get("confirmed")!=="yes"||typeof digest!=="string"||!/^[0-9a-f]{64}$/.test(digest))redirect(href+"?error=invalid_loss");
 try{await confirmAdminElapsedLoss(caseId,reference.trim(),digest);}catch{redirect(href+"?error=loss_unconfirmed");}
 redirect(href+"?success=loss_accepted");
}
