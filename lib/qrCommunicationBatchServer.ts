import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { processQrDocumentBatch,type QrDocumentCursor,type QrDocumentBatchOutcome } from "@/lib/qrCommunicationBatch";

// Internal only. No public route, scheduler or production activation.
export async function processPendingQrDocumentBatch(limit=20,after:QrDocumentCursor|null=null):Promise<QrDocumentBatchOutcome>{
  return processQrDocumentBatch(limit,after,{
    async list(p_limit,cursor){
      const {data,error}=await createAdminClient().rpc("artales_list_pending_qr_communication_documents",{
        p_limit,p_after_at:cursor?.queuedAt??null,p_after_id:cursor?.queueId??null,
      });
      if(error)throw new Error("Document discovery unavailable");
      return data;
    },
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
  });
}
