import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { prepareQrResendEmail,type QrEmailWork,type QrEmailPreparationOutcome } from "@/lib/qrCommunicationEmailPreparation";

// Internal only, called with a trusted job identity, never request JSON.
// No route, scheduler, storage or Resend call. Contact lookup happens only
// after the private stored-job projection has passed identity/byte checks.
export async function preparePendingQrResendEmail(expected:QrEmailWork):Promise<QrEmailPreparationOutcome>{
  if(!isQrOrderId(expected.queueId)||!isQrOrderId(expected.orderId)||!isQrOrderId(expected.recipientUserId))
    return {ok:false,reason:"invalid_email_job"};
  try{
    const client=createAdminClient();
    return await prepareQrResendEmail(expected,{
      async readJob(queueId){
        const {data,error}=await client.rpc("artales_read_qr_document_email_job",{p_queue_id:queueId});
        if(error)throw new Error("Email job unavailable");
        return data;
      },
      async readContact(userId){
        const [auth,profile]=await Promise.all([
          client.auth.admin.getUserById(userId),
          client.from("profiles").select("id,email,is_active").eq("id",userId).maybeSingle(),
        ]);
        if(auth.error||profile.error)throw new Error("Email contact unavailable");
        return {authUser:auth.data.user,profile:profile.data};
      },
    },new Date().toISOString());
  }catch{return {ok:false,reason:"job_unavailable"};}
}
