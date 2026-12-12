import "server-only";
import {createAdminClient} from "@/lib/supabase/admin";
import {isQrOrderId} from "@/lib/manualQrEconomicContract";
import {pinPendingQrResendEmail} from "@/lib/qrCommunicationEmailPinServer";
import {dispatchPendingQrResendEmail,isQrEmailOperational} from "@/lib/qrCommunicationEmailDispatchServer";
import {processQrEmailOrder,type QrEmailOrderOutcome} from "@/lib/qrCommunicationEmailOrder";

// Trusted actor from existing checkout/admin guards. RPC rechecks scope.
export async function processPendingQrEmailsForOrder(actorId:string,orderId:string):Promise<QrEmailOrderOutcome>{
 if(!isQrEmailOperational())return {ok:false,reason:"disabled"};
 if(!isQrOrderId(actorId)||!isQrOrderId(orderId))return {ok:false,reason:"invalid_request"};
 try{
   return await processQrEmailOrder(orderId,true,{
     async list(){
       const {data,error}=await createAdminClient().rpc("artales_list_pending_qr_emails_for_order",{
         p_actor_id:actorId.toLowerCase(),p_order_id:orderId.toLowerCase()});
       if(error)throw Error("Email discovery unavailable");
       return data;
     },
     pin:pinPendingQrResendEmail,
     dispatch:dispatchPendingQrResendEmail,
   });
 }catch{return {ok:false,reason:"discovery_unavailable"};}
}
