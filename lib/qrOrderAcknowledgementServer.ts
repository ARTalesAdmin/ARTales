import "server-only";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { parseQrOrderAcknowledgement, type QrAcknowledgementOutcome } from "@/lib/qrOrderAcknowledgement";

/** Only an active authenticated owner may read this record. Never accept a
 * user ID from a URL/form, and never reconstruct missing historical evidence.
 */
export async function readQrOrderAcknowledgement(orderId: string): Promise<QrAcknowledgementOutcome> {
  if (!isQrOrderId(orderId)) return {ok:false,reason:"order_not_found"};
  const actor=await getCurrentProfile();
  if (!actor) return {ok:false,reason:"not_authenticated"};
  if (!isActiveProfile(actor)) return {ok:false,reason:"inactive_account"};
  const canonicalOrderId=orderId.toLowerCase();
  try {
    const {data,error}=await createAdminClient().rpc("artales_read_own_qr_contract_evidence",{
      p_user_id:actor.id,p_order_id:canonicalOrderId,
    });
    return error?{ok:false,reason:"unknown_result"}:parseQrOrderAcknowledgement(data,canonicalOrderId);
  } catch {
    return {ok:false,reason:"unknown_result"};
  }
}
