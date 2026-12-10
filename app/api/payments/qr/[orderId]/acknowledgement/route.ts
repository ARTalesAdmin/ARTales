import { readQrOrderAcknowledgement } from "@/lib/qrOrderAcknowledgementServer";
import { qrOrderAcknowledgementFilename, renderQrOrderAcknowledgementV1 } from "@/lib/qrOrderAcknowledgement";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";
type RouteContext = { params: Promise<{orderId:string}> };
const headers={
  "Cache-Control":"private, no-store, max-age=0",
  "Content-Type":"text/plain; charset=utf-8",
  "X-Content-Type-Options":"nosniff",
  "X-Robots-Tag":"noindex, nofollow",
  "Referrer-Policy":"no-referrer",
};
export async function GET(_request: Request,context: RouteContext) {
  const {orderId}=await context.params;
  const result=await readQrOrderAcknowledgement(orderId);
  if (!result.ok) {
    if (result.reason==="not_authenticated") return new Response("Unauthorized",{status:401,headers});
    if (result.reason==="inactive_account") return new Response("Forbidden",{status:403,headers});
    if (result.reason==="order_not_found" || result.reason==="historical_evidence_unavailable")
      return new Response("Not found",{status:404,headers});
    return new Response("Document temporarily unavailable",{status:503,headers});
  }
  return new Response(renderQrOrderAcknowledgementV1(result.acknowledgement),{headers:{
    ...headers,"Content-Disposition":'attachment; filename="'+qrOrderAcknowledgementFilename(result.acknowledgement.orderId)+'"',
  }});
}
