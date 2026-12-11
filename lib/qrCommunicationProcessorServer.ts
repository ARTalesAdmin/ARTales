import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { processQrDocument,type QrDocumentWorkItem,type QrDocumentWorkOutcome } from "@/lib/qrCommunicationProcessor";

// Internal server function, intentionally not exposed or invoked by a route.
// A future reviewed worker supplies the authoritative queue identity.
export async function processPendingQrDocument(item:QrDocumentWorkItem):Promise<QrDocumentWorkOutcome>{
  return processQrDocument(item,{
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
