import "server-only";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { isProfileComplete } from "@/lib/profileValidation";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { isQrDocumentKind, parseQrDocumentIndex, parseQrIssuedDocument, type QrDocumentIndex } from "@/lib/qrIssuedDocuments";

async function activeAccount() {
  const profile=await getCurrentProfile();
  return profile && isActiveProfile(profile) && isProfileComplete(profile) ? profile : null;
}
export async function listOwnQrIssuedDocuments(): Promise<QrDocumentIndex | null> {
  const profile = await activeAccount();
  if (!profile) return null;
  try {
    const {data,error}=await createAdminClient().rpc("artales_list_own_qr_issued_documents",{p_user_id:profile.id});
    return error ? null : parseQrDocumentIndex(data);
  } catch { return null; }
}
export async function readOwnQrIssuedDocument(orderId: string, kind: string): Promise<
 {status:200;content:string}|{status:401|404|503}
> {
  if (!isQrOrderId(orderId)||!isQrDocumentKind(kind)) return {status:404};
  const profile = await activeAccount();
  if (!profile) return {status:401};
  try {
    const {data,error}=await createAdminClient().rpc("artales_read_own_qr_issued_document",{
      p_user_id:profile.id,p_order_id:orderId,p_kind:kind,
    });
    if (error) return {status:503};
    if (data?.code==="document_unavailable") return {status:404};
    const content=parseQrIssuedDocument(data,orderId,kind);
    return content===null ? {status:503} : {status:200,content};
  } catch { return {status:503}; }
}
