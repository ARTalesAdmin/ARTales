import { readOwnStoredQrDocument } from "@/lib/qrCommunicationStoredDocumentServer";
import { storedQrDocumentResponse } from "@/lib/qrCommunicationDownload";

export const dynamic="force-dynamic";
export const runtime="nodejs";
type RouteContext={params:Promise<{orderId:string;kind:string}>};
export async function GET(_request:Request,context:RouteContext){
  const {orderId,kind}=await context.params;
  if(kind!=="seller-acceptance"&&kind!=="payment-receipt"){
    return storedQrDocumentResponse({ok:false,reason:"order_not_found"});
  }
  return storedQrDocumentResponse(await readOwnStoredQrDocument(orderId,kind));
}
