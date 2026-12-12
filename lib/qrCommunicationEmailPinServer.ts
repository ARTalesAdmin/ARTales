import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { preparePendingQrResendEmail } from "@/lib/qrCommunicationEmailPreparationServer";
import { type QrEmailWork,type QrEmailPreparationOutcome } from "@/lib/qrCommunicationEmailPreparation";
import { pinPreparedQrEmail,type QrEmailPinOutcome } from "@/lib/qrCommunicationEmailPin";

// Internal only, trusted job identity. No route, scheduler or provider call.
export async function pinPendingQrResendEmail(expected:QrEmailWork):
 Promise<QrEmailPinOutcome|Extract<QrEmailPreparationOutcome,{ok:false}>>{
 const prepared=await preparePendingQrResendEmail(expected);
 if(!prepared.ok)return prepared;
 return pinPreparedQrEmail(prepared.prepared,async input=>{
   const {data,error}=await createAdminClient().rpc("artales_pin_qr_document_email",input);
   if(error)throw new Error("Email envelope pin unavailable");
   return data;
 });
}
