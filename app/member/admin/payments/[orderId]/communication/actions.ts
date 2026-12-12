"use server";
import {processPendingQrEmailsForOrder} from "@/lib/qrCommunicationEmailOrderServer";
import {redirect} from "next/navigation";
import {requireAdmin} from "@/lib/guards";
import {isQrOrderId} from "@/lib/manualQrEconomicContract";
import {isQrReviewKind,isQrReviewReference} from "@/lib/qrCommunicationAdmin";
import {recordQrEmailReview} from "@/lib/qrCommunicationAdminServer";
export async function recordEmailReviewAction(form:FormData){
 const actor=await requireAdmin();
 const orderId=form.get("order_id"),queueId=form.get("queue_id"),kind=form.get("kind"),reference=form.get("reference");
 if(!isQrOrderId(orderId))redirect("/member/admin/payments?error=missing_order");
 const href="/member/admin/payments/"+encodeURIComponent(orderId)+"/communication?review=";
 if(!isQrOrderId(queueId)||!isQrReviewKind(kind)||!isQrReviewReference(reference)||form.get("attested")!=="yes")redirect(href+"unconfirmed");
 let confirmed=false;
 try{await recordQrEmailReview({actorId:actor.id,orderId,queueId,kind,reference});confirmed=true;}catch{/* no inferred success */}
 redirect(href+(confirmed?"recorded":"unconfirmed"));
}

export async function processEmailOrderAction(form:FormData){
 const actor=await requireAdmin();
 const orderId=form.get("order_id");
 if(!isQrOrderId(orderId))redirect("/member/admin/payments?error=missing_order");
 const result=await processPendingQrEmailsForOrder(actor.id,orderId);
 const status=!result.ok?(result.reason==="disabled"?"disabled":"deferred"):result.deferred?"deferred":"checked";
 redirect("/member/admin/payments/"+encodeURIComponent(orderId)+"/communication?email="+status);
}
