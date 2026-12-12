import { createAdminClient } from "@/lib/supabase/admin";
import { receiveQrDeliveryWebhook } from "@/lib/qrCommunicationEmailDelivery";
export const runtime="nodejs";
export const dynamic="force-dynamic";
export async function POST(request:Request){
 const secret=process.env.ARTALES_RESEND_WEBHOOK_SECRET;
 if(process.env.VERCEL_ENV!=="production"||process.env.ARTALES_TRANSACTIONAL_EMAIL_ENABLED!=="true"||!secret)
   return new Response(null,{status:503});
 // Bound streaming input before allocating the full raw body.
 const reader=request.body?.getReader();
 if(!reader)return new Response(null,{status:400});
 const chunks:Uint8Array[]=[];let size=0;
 try{
   while(true){
     const {done,value}=await reader.read();
     if(done)break;
     size+=value.byteLength;
     if(size>262144){await reader.cancel();return new Response(null,{status:413});}
     chunks.push(value);
   }
 }catch{return new Response(null,{status:400});}
 const status=await receiveQrDeliveryWebhook(Buffer.concat(chunks),request.headers,secret,Date.now(),async event=>{
   const {data,error}=await createAdminClient().rpc("artales_record_qr_email_delivery_event",event);
   if(error)throw new Error("Delivery evidence unavailable");
   return data;
 });
 return new Response(null,{status,headers:{"Cache-Control":"no-store"}});
}
