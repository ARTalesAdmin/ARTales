import "server-only";
import {after} from "next/server";
import {processPendingQrEmailsForOrder} from "@/lib/qrCommunicationEmailOrderServer";
import {isQrEmailOperational} from "@/lib/qrCommunicationEmailDispatchServer";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { processQrDocumentBatch,processQrOrderDocuments,type QrDocumentCursor,type QrDocumentBatchOutcome } from "@/lib/qrCommunicationBatch";
import { type QrDocumentWorkPort } from "@/lib/qrCommunicationProcessor";

function documentPort():QrDocumentWorkPort{
  return {
    async read(queueId){
      const {data,error}=await createAdminClient().rpc("artales_read_qr_communication_source",{p_queue_id:queueId});
      if(error)throw new Error("Document source unavailable");
      return data;
    },
    async store(input){
      const {data,error}=await createAdminClient().rpc("artales_store_qr_communication_document",input);
      if(error)throw new Error("Document store unavailable");
      return data;
    },
  };
}
// Internal bounded global page, not exposed to customers or scheduled here.
export async function processPendingQrDocumentBatch(limit=20,after:QrDocumentCursor|null=null):Promise<QrDocumentBatchOutcome>{
  return processQrDocumentBatch(limit,after,{
    ...documentPort(),
    async list(p_limit,cursor){
      const {data,error}=await createAdminClient().rpc("artales_list_pending_qr_communication_documents",{
        p_limit,p_after_at:cursor?.queuedAt??null,p_after_id:cursor?.queueId??null,
      });
      if(error)throw new Error("Document discovery unavailable");
      return data;
    },
  });
}
// Called only with a server-verified actor after authoritative order/payment
// success, or from the guarded admin retry action. The RPC independently
// checks actor/order scope. Never process other customers' pending work.
export async function processPendingQrDocumentsForOrder(actorId:string,orderId:string):Promise<QrDocumentBatchOutcome>{
  if(!isQrOrderId(actorId)||!isQrOrderId(orderId))return {ok:false,reason:"invalid_request"};
  try{
    const outcome=await processQrOrderDocuments(orderId,{
      ...documentPort(),
      async list(){
        const {data,error}=await createAdminClient().rpc("artales_list_pending_qr_documents_for_order",{
          p_actor_id:actorId.toLowerCase(),p_order_id:orderId.toLowerCase(),
        });
        if(error)throw new Error("Order document discovery unavailable");
        return data;
      },
    });
    if(!outcome.ok||outcome.unconfirmed>0)console.warn("QR document processing remains unconfirmed");
    if(isQrEmailOperational()){
      try{after(async()=>{await processPendingQrEmailsForOrder(actorId,orderId);});}catch{/* durable jobs remain available for admin */}
    }
    return outcome;
  }catch{
    // Do not turn an already committed economic result into an apparent
    // failed order or payment. Leave the immutable source for retry.
    console.warn("QR document processing remains unconfirmed");
    return {ok:false,reason:"discovery_unavailable"};
  }
}
