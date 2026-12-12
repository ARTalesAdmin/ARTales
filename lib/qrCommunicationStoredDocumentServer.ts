import "server-only";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { type QrOrderDocumentKind } from "@/lib/qrOrderDocuments";
import { parseStoredQrDocument,storedQrDocumentDbKind,type StoredQrDocumentOutcome } from "@/lib/qrCommunicationStoredDocument";

// Read-only owner-scoped adapter used by the draft checkout and download
// route. Production activation still requires the approved database rollout.
export async function readOwnStoredQrDocument(orderId:string,kind:QrOrderDocumentKind):Promise<StoredQrDocumentOutcome>{
  const dbKind=storedQrDocumentDbKind(kind);
  if(!isQrOrderId(orderId)||!dbKind)return {ok:false,reason:"order_not_found"};
  const actor=await getCurrentProfile();
  if(!actor)return {ok:false,reason:"not_authenticated"};
  if(!isActiveProfile(actor))return {ok:false,reason:"inactive_account"};
  const canonicalOrderId=orderId.toLowerCase();
  try{
    const {data,error}=await createAdminClient().rpc("artales_read_own_qr_communication_document",{
      p_user_id:actor.id,p_order_id:canonicalOrderId,p_kind:dbKind,
    });
    if(error)return {ok:false,reason:"unknown_result"};
    return parseStoredQrDocument(data,canonicalOrderId,kind);
  }catch{return {ok:false,reason:"unknown_result"};}
}
