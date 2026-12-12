import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { preparePendingQrResendEmail } from "@/lib/qrCommunicationEmailPreparationServer";
import { type QrEmailWork } from "@/lib/qrCommunicationEmailPreparation";
import { canDispatchQrEmail,dispatchPinnedQrEmail,type QrEmailDispatchOutcome } from "@/lib/qrCommunicationEmailDispatch";

// Internal candidate only. No route, cron, checkout hook or public action.
// Production config requires separate explicit release authorization.
function dispatchConfig(){return {VERCEL_ENV:process.env.VERCEL_ENV,
 ARTALES_TRANSACTIONAL_EMAIL_ENABLED:process.env.ARTALES_TRANSACTIONAL_EMAIL_ENABLED,
 RESEND_API_KEY:process.env.RESEND_API_KEY};}
export function isQrEmailOperational(){return canDispatchQrEmail(dispatchConfig())&&/^whsec_[A-Za-z0-9+/]+={0,2}$/.test(process.env.ARTALES_RESEND_WEBHOOK_SECRET??"");}
export async function dispatchPendingQrResendEmail(work:QrEmailWork):Promise<QrEmailDispatchOutcome>{
 const config=dispatchConfig();
 if(!isQrEmailOperational())return {ok:false,reason:"disabled"};
 try{
   const client=createAdminClient();
   return await dispatchPinnedQrEmail(work,config,{
     async readPinned(id){
       const {data,error}=await client.rpc("artales_read_pinned_qr_document_email",{p_queue_id:id});
       if(error)throw new Error("Email pin unavailable");
       return data;
     },
     prepareFresh:preparePendingQrResendEmail,
     async begin(input){
       const {data,error}=await client.rpc("artales_begin_qr_email_attempt",input);
       if(error)throw new Error("Email attempt unavailable");
       return data;
     },
     async record(input){
       const {data,error}=await client.rpc("artales_record_qr_email_attempt_result",input);
       if(error)throw new Error("Email result unavailable");
       return data;
     },
     request:(url,init)=>fetch(url,init),
     now:()=>Date.now(),
   });
 }catch{return {ok:false,reason:"attempt_unconfirmed"};}
}
