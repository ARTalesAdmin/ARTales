import QRCode from "qrcode";
import { NextResponse } from "next/server";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { getManualQrOrderSummary } from "@/lib/manualQrPayments";

export const dynamic = "force-dynamic";
type RouteContext = { params: Promise<{ orderId: string }> };
const headers={"Cache-Control":"private, no-store","X-Content-Type-Options":"nosniff"};
export async function GET(_request: Request, context: RouteContext) {
  const {orderId}=await context.params;
  const user=await getCurrentProfile();
  if (!user) return new NextResponse("Unauthorized",{status:401,headers});
  if (!isActiveProfile(user)) return new NextResponse("Forbidden",{status:403,headers});
  const order=await getManualQrOrderSummary(user.id,orderId);
  if (!order) return new NextResponse("Not found",{status:404,headers});
  // Closed, ambiguous and non-QR orders must never produce a payable QR.
  if (!order.qrPayload) return new NextResponse("Payment instruction unavailable",{status:422,headers});
  const svg=await QRCode.toString(order.qrPayload,{type:"svg",errorCorrectionLevel:"M",margin:1,width:240});
  return new NextResponse(svg,{headers:{...headers,"Content-Type":"image/svg+xml; charset=utf-8"}});
}
