import { readQrSellerAcceptance,readQrPaymentReceipt } from "@/lib/qrOrderDocumentsServer";
import { qrOrderDocumentFilename,renderQrSellerAcceptanceV1,renderQrPaymentReceiptV1,
  type QrOrderDocumentFailure } from "@/lib/qrOrderDocuments";

export const dynamic="force-dynamic";
export const runtime="nodejs";
type RouteContext={params:Promise<{orderId:string;kind:string}>};
const headers={
  "Cache-Control":"private, no-store, max-age=0",
  "Content-Type":"text/plain; charset=utf-8",
  "X-Content-Type-Options":"nosniff","X-Robots-Tag":"noindex, nofollow","Referrer-Policy":"no-referrer",
};
function denied(result:QrOrderDocumentFailure){
  if(result.reason==="not_authenticated")return new Response("Unauthorized",{status:401,headers});
  if(result.reason==="inactive_account")return new Response("Forbidden",{status:403,headers});
  if(result.reason==="unknown_result")return new Response("Document temporarily unavailable",{status:503,headers});
  return new Response("Not found",{status:404,headers});
}
function download(body:string,filename:string){
  return new Response(body,{headers:{...headers,"Content-Disposition":'attachment; filename="'+filename+'"'}});
}
export async function GET(_request:Request,context:RouteContext){
  const {orderId,kind}=await context.params;
  if(kind==="seller-acceptance"){
    const r=await readQrSellerAcceptance(orderId);
    return r.ok?download(renderQrSellerAcceptanceV1(r.acceptance),qrOrderDocumentFilename(r.acceptance.orderId,kind)):denied(r);
  }
  if(kind==="payment-receipt"){
    const r=await readQrPaymentReceipt(orderId);
    return r.ok?download(renderQrPaymentReceiptV1(r.receipt),qrOrderDocumentFilename(r.receipt.orderId,kind)):denied(r);
  }
  return new Response("Not found",{status:404,headers});
}
