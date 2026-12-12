// Internal one-attempt Resend transport. A confirmed database INSERT winner
// is the only authority to call the provider. No retry loop or delivery claim.
import { createHash } from "node:crypto";
import { isQrOrderId } from "./manualQrEconomicContract";
import { type QrEmailWork,type QrEmailPreparationOutcome } from "./qrCommunicationEmailPreparation";

type Prepared=Extract<QrEmailPreparationOutcome,{ok:true}>["prepared"];
export type QrEmailDispatchConfig=Readonly<{
 VERCEL_ENV?:string;ARTALES_TRANSACTIONAL_EMAIL_ENABLED?:string;RESEND_API_KEY?:string;
}>;
export type QrEmailBeginInput=Readonly<{
 p_queue_id:string;p_order_id:string;p_recipient_user_id:string;p_payload_sha256:string;
 p_email_confirmed_at:string;p_contact_observed_at:string;
}>;
export type QrEmailResultInput=Readonly<{
 p_queue_id:string;p_attempt_id:string;p_payload_sha256:string;
 p_outcome:"provider_accepted"|"unknown"|"not_sent";p_provider_message_id:string|null;
}>;
export type QrEmailDispatchPort={
 readPinned:(id:string)=>Promise<unknown>;
 prepareFresh:(work:QrEmailWork)=>Promise<QrEmailPreparationOutcome>;
 begin:(input:QrEmailBeginInput)=>Promise<unknown>;
 record:(input:QrEmailResultInput)=>Promise<unknown>;
 request:(url:string,init:RequestInit)=>Promise<Response>;
 now:()=>number;
};
type Failure="disabled"|"invalid_work"|"pin_unavailable"|"contact_review_required"|"envelope_mismatch"|
 "attempt_exists"|"attempt_unconfirmed"|"result_unconfirmed";
export type QrEmailDispatchOutcome={ok:true;attemptId:string;outcome:QrEmailResultInput["p_outcome"];providerMessageId:string|null}|
 {ok:false;reason:Failure};
function failure(reason:Failure):QrEmailDispatchOutcome{return {ok:false,reason};}
function obj(raw:unknown):Record<string,unknown>|null{
 return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function exactKeys(r:Record<string,unknown>,keys:readonly string[]){
 return Object.keys(r).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
function instant(raw:unknown):number|null{
 if(typeof raw!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(raw))return null;
 const n=Date.parse(raw);return Number.isFinite(n)?n:null;
}
const digest=/^[a-f0-9]{64}$/;
export function canDispatchQrEmail(config:QrEmailDispatchConfig):boolean{
 return config.VERCEL_ENV==="production"&&config.ARTALES_TRANSACTIONAL_EMAIL_ENABLED==="true"&&
   typeof config.RESEND_API_KEY==="string"&&/^re_[A-Za-z0-9_-]+$/.test(config.RESEND_API_KEY);
}
function matchesPin(r:Record<string,unknown>,p:Prepared,work:QrEmailWork):boolean{
 const confirmed=instant(r.email_confirmed_at),observed=instant(r.contact_observed_at),pinned=instant(r.pinned_at);
 const fresh=instant(p.observedAt);
 return exactKeys(r,["ok","code","queue_id","order_id","recipient_user_id","document_sha256","template_version",
 "envelope_version","email_confirmed_at","contact_observed_at","pinned_at","payload_json","payload_sha256","idempotency_key"])&&
 r.ok===true&&r.code==="email_envelope_pinned"&&r.queue_id===work.queueId&&r.order_id===work.orderId&&
 r.recipient_user_id===work.recipientUserId&&p.queueId===work.queueId&&p.orderId===work.orderId&&p.recipientUserId===work.recipientUserId&&
 r.template_version==="artales-qr-document-email-v1"&&p.templateVersion===r.template_version&&
 r.envelope_version==="artales-qr-resend-envelope-v1"&&p.envelopeVersion===r.envelope_version&&
 r.document_sha256===p.documentSha256&&digest.test(p.documentSha256)&&r.payload_sha256===p.payloadSha256&&
 digest.test(p.payloadSha256)&&r.payload_json===p.payloadJson&&
 typeof p.payloadJson==="string"&&Buffer.byteLength(p.payloadJson,"utf8")>=2&&Buffer.byteLength(p.payloadJson,"utf8")<=6291456&&
 createHash("sha256").update(p.payloadJson,"utf8").digest("hex")===p.payloadSha256&&
 r.idempotency_key===p.idempotencyKey&&p.idempotencyKey==="qr-document-email/v1/"+work.queueId&&
 confirmed!==null&&confirmed===instant(p.emailConfirmedAt)&&observed!==null&&pinned!==null&&fresh!==null&&
 confirmed<=observed&&observed<=pinned&&pinned<=fresh;
}
function isFresh(observed:number,now:number){
 return Number.isFinite(now)&&observed<=now&&now-observed<=60000;
}

export async function dispatchPinnedQrEmail(work:QrEmailWork,config:QrEmailDispatchConfig,
 port:QrEmailDispatchPort):Promise<QrEmailDispatchOutcome>{
 if(!canDispatchQrEmail(config))return failure("disabled");
 if(!isQrOrderId(work.queueId)||!isQrOrderId(work.orderId)||!isQrOrderId(work.recipientUserId))return failure("invalid_work");
 let pin:Record<string,unknown>|null;
 try{pin=obj(await port.readPinned(work.queueId));}catch{return failure("pin_unavailable");}
 if(!pin||pin.ok!==true||pin.code!=="email_envelope_pinned"||pin.queue_id!==work.queueId||
   pin.order_id!==work.orderId||pin.recipient_user_id!==work.recipientUserId)return failure("pin_unavailable");
 // Reuse V1 preparation from the authoritative stored document and a new
 // Auth/profile observation; never send a freshly changed version.
 let fresh:QrEmailPreparationOutcome;
 try{fresh=await port.prepareFresh(work);}catch{return failure("contact_review_required");}
 if(!fresh.ok)return failure("contact_review_required");
 const p=fresh.prepared,observed=instant(p.observedAt);
 if(!matchesPin(pin,p,work))return failure("envelope_mismatch");
 if(observed===null||!isFresh(observed,port.now()))return failure("contact_review_required");
 let a:Record<string,unknown>|null;
 try{a=obj(await port.begin({p_queue_id:work.queueId,p_order_id:work.orderId,p_recipient_user_id:work.recipientUserId,
 p_payload_sha256:p.payloadSha256,p_email_confirmed_at:p.emailConfirmedAt,p_contact_observed_at:p.observedAt}));}
 catch{return failure("attempt_unconfirmed");}
 if(a?.ok===false&&exactKeys(a,["ok","code"])&&(a.code==="attempt_exists"||a.code==="envelope_mismatch"||a.code==="contact_review_required"))
   return failure(a.code);
 const started=instant(a?.started_at);
 if(!a||!exactKeys(a,["ok","code","queue_id","attempt_id","payload_sha256","started_at"])||
   a.ok!==true||a.code!=="email_attempt_started"||a.queue_id!==work.queueId||!isQrOrderId(a.attempt_id)||
   a.payload_sha256!==p.payloadSha256||started===null||started<observed)return failure("attempt_unconfirmed");
 const attemptId=a.attempt_id;
 let outcome:QrEmailResultInput["p_outcome"]="not_sent";
 let providerMessageId:string|null=null;
 if(isFresh(observed,port.now())&&isFresh(started,port.now())&&canDispatchQrEmail(config)){
   outcome="unknown";
   try{
     const response=await port.request("https://api.resend.com/emails",{
       method:"POST",headers:{"Authorization":"Bearer "+config.RESEND_API_KEY,"Content-Type":"application/json",
         "Idempotency-Key":p.idempotencyKey},
       body:p.payloadJson,redirect:"error",cache:"no-store",signal:AbortSignal.timeout(10000),
     });
     // Every non-success/ambiguous response is conservative unknown. A
     // provider ID acknowledges acceptance only, not delivered or read.
     if(response.ok){
       const body=obj(await response.json());
       if(body&&isQrOrderId(body.id)){providerMessageId=body.id.toLowerCase();outcome="provider_accepted";}
     }
   }catch{/* Unknown external outcome; never retry the network call here. */}
 }
 let result:Record<string,unknown>|null;
 try{result=obj(await port.record({p_queue_id:work.queueId,p_attempt_id:attemptId,p_payload_sha256:p.payloadSha256,
 p_outcome:outcome,p_provider_message_id:providerMessageId}));}catch{return failure("result_unconfirmed");}
 const recorded=instant(result?.recorded_at);
 if(!result||!exactKeys(result,["ok","code","queue_id","attempt_id","outcome","provider_message_id","recorded_at"])||
   result.ok!==true||result.code!=="email_attempt_result_recorded"||result.queue_id!==work.queueId||
   result.attempt_id!==attemptId||result.outcome!==outcome||result.provider_message_id!==providerMessageId||
   recorded===null||recorded<started)return failure("result_unconfirmed");
 return {ok:true,attemptId,outcome,providerMessageId};
}
