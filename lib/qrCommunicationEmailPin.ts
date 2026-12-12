// Internal acknowledgement of an immutable pin, not dispatch authority.
import { createHash } from "node:crypto";
import { isQrOrderId } from "./manualQrEconomicContract";
import { type QrEmailPreparationOutcome } from "./qrCommunicationEmailPreparation";
type Prepared=Extract<QrEmailPreparationOutcome,{ok:true}>["prepared"];
export type QrEmailPinInput=Readonly<{
 p_queue_id:string;p_order_id:string;p_recipient_user_id:string;p_document_sha256:string;
 p_payload_json:string;p_payload_sha256:string;p_email_confirmed_at:string;p_contact_observed_at:string;
}>;
export type QrEmailPinOutcome={ok:true;queueId:string;payloadSha256:string;pinnedAt:string}|
 {ok:false;reason:"invalid_envelope"|"job_mismatch"|"envelope_conflict"|"unknown_result"};
function record(raw:unknown):Record<string,unknown>|null{
 return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function exactKeys(r:Record<string,unknown>,keys:readonly string[]){
 return Object.keys(r).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
const digest=/^[a-f0-9]{64}$/;
function instant(raw:unknown):number|null{
 if(typeof raw!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(raw))return null;
 const n=Date.parse(raw);return Number.isFinite(n)?n:null;
}
export async function pinPreparedQrEmail(p:Prepared,store:(input:QrEmailPinInput)=>Promise<unknown>):Promise<QrEmailPinOutcome>{
 const observed=instant(p.observedAt),confirmed=instant(p.emailConfirmedAt);
 if(!isQrOrderId(p.queueId)||!isQrOrderId(p.orderId)||!isQrOrderId(p.recipientUserId)||
   p.idempotencyKey!=="qr-document-email/v1/"+p.queueId||p.envelopeVersion!=="artales-qr-resend-envelope-v1"||
   p.templateVersion!=="artales-qr-document-email-v1"||!digest.test(p.documentSha256)||!digest.test(p.payloadSha256)||
   typeof p.payloadJson!=="string"||Buffer.byteLength(p.payloadJson,"utf8")<2||Buffer.byteLength(p.payloadJson,"utf8")>6291456||
   createHash("sha256").update(p.payloadJson,"utf8").digest("hex")!==p.payloadSha256||
   confirmed===null||observed===null||confirmed>observed)return {ok:false,reason:"invalid_envelope"};
 let raw:unknown;
 try{raw=await store({p_queue_id:p.queueId,p_order_id:p.orderId,p_recipient_user_id:p.recipientUserId,
   p_document_sha256:p.documentSha256,p_payload_json:p.payloadJson,p_payload_sha256:p.payloadSha256,
   p_email_confirmed_at:p.emailConfirmedAt,p_contact_observed_at:p.observedAt});}
 catch{return {ok:false,reason:"unknown_result"};}
 const r=record(raw);
 if(r?.ok===false&&exactKeys(r,["ok","code"])&&(r.code==="job_mismatch"||r.code==="envelope_conflict"||r.code==="invalid_envelope"))
   return {ok:false,reason:r.code};
 const pinned=instant(r?.pinned_at);
 if(!r||!exactKeys(r,["ok","code","queue_id","document_sha256","payload_sha256","idempotency_key","pinned_at"])||
   r.ok!==true||r.code!=="email_envelope_pinned"||r.queue_id!==p.queueId||r.document_sha256!==p.documentSha256||
   r.payload_sha256!==p.payloadSha256||r.idempotency_key!==p.idempotencyKey||pinned===null||
   confirmed>pinned||typeof r.pinned_at!=="string")return {ok:false,reason:"unknown_result"};
 return {ok:true,queueId:p.queueId,payloadSha256:p.payloadSha256,pinnedAt:r.pinned_at};
}
