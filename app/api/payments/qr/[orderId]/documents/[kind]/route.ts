import { readOwnStoredQrDocument } from "@/lib/qrCommunicationStoredDocumentServer";
import { storedQrDocumentResponse } from "@/lib/qrCommunicationDownload";

export const dynamic="force-dynamic";
export const runtime="nodejs";
type RouteContext={params:Promise<{orderId:string;kind:string}>};
export async function GET(request:Request,context:RouteContext){
  const {orderId,kind}=await context.params;
  if(kind!=="seller-acceptance"&&kind!=="payment-receipt"){
    return storedQrDocumentResponse({ok:false,reason:"order_not_found"});
  }
  const formats=new URL(request.url).searchParams.getAll("format");
  if(formats.length>1||(formats.length===1&&formats[0]!=="txt"&&formats[0]!=="print")){
    return storedQrDocumentResponse({ok:false,reason:"order_not_found"});
  }
  return storedQrDocumentResponse(await readOwnStoredQrDocument(orderId,kind),formats[0]==="print"?"print":"txt");
}
