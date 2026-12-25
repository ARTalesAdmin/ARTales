import { readOwnQrIssuedDocument } from "@/lib/qrIssuedDocumentsServer";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";
const headers={"Cache-Control":"private, no-store","X-Content-Type-Options":"nosniff","Content-Type":"text/plain; charset=utf-8"};
export async function GET(_request:Request,{params}:{params:Promise<{orderId:string;kind:string}>}) {
  const {orderId,kind}=await params;
  const result=await readOwnQrIssuedDocument(orderId,kind);
  if (result.status!==200) return new Response("Document unavailable",{status:result.status,headers});
  // orderId and kind are validated by the server reader before this branch.
  return new Response(result.content,{headers:{...headers,"Content-Disposition":'attachment; filename="ARTales-'+orderId+'-'+kind+'.txt"'}});
}
