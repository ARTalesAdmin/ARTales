import { createAdminClient } from "@/lib/supabase/admin";
import { receiveMailDeliveryWebhook } from "@/lib/transactionalMailWebhook";
export const runtime="nodejs";
export const dynamic="force-dynamic";
export async function POST(request:Request){
 // Continue recording delivery even when dispatch is disabled for rollback.
 const secret=process.env.ARTALES_RESEND_WEBHOOK_SECRET;
 if(process.env.VERCEL_ENV!=="production"||!secret)return new Response(null,{status:503});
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
 const status=await receiveMailDeliveryWebhook(Buffer.concat(chunks),request.headers,secret,Date.now(),async event=>{
   const {data,error}=await createAdminClient().rpc("artales_record_document_mail_event",event);
   if(error)throw Error("Delivery evidence unavailable");
   return data;
 });
 return new Response(null,{status,headers:{"Cache-Control":"no-store"}});
}
