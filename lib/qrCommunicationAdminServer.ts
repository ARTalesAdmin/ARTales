import "server-only";
import {createAdminClient} from "@/lib/supabase/admin";
import {isQrOrderId} from "@/lib/manualQrEconomicContract";
import {parseQrOrderCommunication,parseQrManualReviewAck,isQrReviewReference,isQrReviewKind,type QrReviewKind} from "@/lib/qrCommunicationAdmin";
export async function readQrOrderCommunication(actorId:string,orderId:string){
 if(!isQrOrderId(actorId)||!isQrOrderId(orderId))throw Error("Invalid identity");
 const {data,error}=await createAdminClient().rpc("artales_read_qr_order_communication",{p_actor_id:actorId,p_order_id:orderId});
 if(error)throw Error("Communication unavailable");
 return parseQrOrderCommunication(data,orderId.toLowerCase());
}
export async function recordQrEmailReview(input:{actorId:string;orderId:string;queueId:string;kind:QrReviewKind;reference:string}){
 if(!isQrOrderId(input.actorId)||!isQrOrderId(input.orderId)||!isQrOrderId(input.queueId)||!isQrReviewKind(input.kind)||!isQrReviewReference(input.reference))throw Error("Invalid review");
 const {data,error}=await createAdminClient().rpc("artales_record_qr_email_manual_review",{
 p_actor_id:input.actorId,p_order_id:input.orderId,p_queue_id:input.queueId,p_review_kind:input.kind,p_evidence_ref:input.reference});
 if(error)throw Error("Review unconfirmed");
 return parseQrManualReviewAck(data,input.queueId.toLowerCase(),input.kind);
}
