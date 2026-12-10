import "server-only";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { createAdminClient } from "@/lib/supabase/admin";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { parseQrSellerAcceptance, parseQrPaymentReceipt, type QrOrderDocumentFailure,
  type QrSellerAcceptanceOutcome, type QrPaymentReceiptOutcome } from "@/lib/qrOrderDocuments";

type OwnRaw={ok:true;raw:unknown;orderId:string}|QrOrderDocumentFailure;
async function readOwnQrDocument(orderId:string,rpc:"artales_read_own_qr_seller_acceptance"|"artales_read_own_qr_payment_receipt"):Promise<OwnRaw>{
  if(!isQrOrderId(orderId))return {ok:false,reason:"order_not_found"};
  const actor=await getCurrentProfile();
  if(!actor)return {ok:false,reason:"not_authenticated"};
  if(!isActiveProfile(actor))return {ok:false,reason:"inactive_account"};
  const canonicalOrderId=orderId.toLowerCase();
  try{
    const {data,error}=await createAdminClient().rpc(rpc,{p_user_id:actor.id,p_order_id:canonicalOrderId});
    return error?{ok:false,reason:"unknown_result"}:{ok:true,raw:data,orderId:canonicalOrderId};
  }catch{return {ok:false,reason:"unknown_result"};}
}
export async function readQrSellerAcceptance(orderId:string):Promise<QrSellerAcceptanceOutcome>{
  const r=await readOwnQrDocument(orderId,"artales_read_own_qr_seller_acceptance");
  return r.ok?parseQrSellerAcceptance(r.raw,r.orderId):r;
}
export async function readQrPaymentReceipt(orderId:string):Promise<QrPaymentReceiptOutcome>{
  const r=await readOwnQrDocument(orderId,"artales_read_own_qr_payment_receipt");
  return r.ok?parseQrPaymentReceipt(r.raw,r.orderId):r;
}
