// Raw-body verification for Resend's Svix webhook protocol. No user session,
// outbound request, secret logging or automatic resend.
import { createHmac,createHash,timingSafeEqual } from "node:crypto";
import { isQrOrderId } from "./manualQrEconomicContract";
const eventTypes=["email.sent","email.delivered","email.delivery_delayed","email.bounced","email.failed","email.suppressed","email.complained"] as const;
type EventType=typeof eventTypes[number];
export type QrDeliveryEventInput={
 p_event_id:string;p_provider_message_id:string;p_event_type:EventType;p_event_at:string;
 p_payload_sha256:string;p_from:string;p_to:string;p_subject:string;
};
function obj(raw:unknown):Record<string,unknown>|null{
 return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
export function verifyQrDeliveryWebhook(raw:Buffer,headers:Headers,secret:string,now:number):
 {ok:true;event:QrDeliveryEventInput|null}|{ok:false;reason:"invalid_signature"|"invalid_event"}{
 const invalid={ok:false,reason:"invalid_signature"} as const;
 const id=headers.get("svix-id"),ts=headers.get("svix-timestamp"),sig=headers.get("svix-signature");
 if(!id||!/^[A-Za-z0-9_-]{1,128}$/.test(id)||!ts||!/^\d{1,12}$/.test(ts)||
 !sig||sig.length>4096||!Number.isFinite(now)||Math.abs(now/1000-Number(ts))>300||
 !/^whsec_[A-Za-z0-9+/]+={0,2}$/.test(secret)||raw.length===0||raw.length>262144)return invalid;
 const key=Buffer.from(secret.slice(6),"base64");
 if(key.length<16)return invalid;
 const mac=createHmac("sha256",key).update(id+"."+ts+".","utf8").update(raw).digest();
 if(!sig.split(" ").some(s=>{
   if(!/^v1,[A-Za-z0-9+/]+={0,2}$/.test(s))return false;
   const candidate=Buffer.from(s.slice(3),"base64");
   return candidate.length===mac.length&&timingSafeEqual(candidate,mac);
 }))return invalid;
 const bad={ok:false,reason:"invalid_event"} as const;
 let body:Record<string,unknown>|null;
 try{body=obj(JSON.parse(new TextDecoder("utf-8",{fatal:true}).decode(raw)));}catch{return bad;}
 if(!body||typeof body.type!=="string")return bad;
 if(!eventTypes.includes(body.type as EventType))return {ok:true,event:null};
 const data=obj(body.data);
 // Dedicated endpoint may receive other account messages. Ignore unrelated
 // senders, but require one exact destination for our transactional sender.
 if(!data||typeof data.from!=="string")return bad;
 if(data.from!=="ARTales <notifications@artales.net>"&&data.from!=="notifications@artales.net")
   return {ok:true,event:null};
 const eventAt=body.created_at;
 if(!isQrOrderId(data.email_id)||typeof eventAt!=="string"||
 !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(eventAt)||
 !Number.isFinite(Date.parse(eventAt))||Date.parse(eventAt)>now+300000||
 !Array.isArray(data.to)||data.to.length!==1||typeof data.to[0]!=="string"||
 data.to[0].length>254||typeof data.subject!=="string"||data.subject.length>512)return bad;
 return {ok:true,event:{p_event_id:id,p_provider_message_id:data.email_id.toLowerCase(),p_event_type:body.type as EventType,
 p_event_at:eventAt,p_payload_sha256:createHash("sha256").update(raw).digest("hex"),p_from:data.from,p_to:data.to[0],p_subject:data.subject}};
}
export async function receiveQrDeliveryWebhook(raw:Buffer,headers:Headers,secret:string,now:number,
 record:(event:QrDeliveryEventInput)=>Promise<unknown>):Promise<number>{
 const checked=verifyQrDeliveryWebhook(raw,headers,secret,now);
 if(!checked.ok)return checked.reason==="invalid_signature"?401:400;
 if(!checked.event)return 200;
 const event=checked.event;
 let result:Record<string,unknown>|null;
 try{result=obj(await record(event));}catch{return 503;}
 if(result?.ok===true&&result.code==="delivery_event_recorded"&&result.event_id===event.p_event_id&&
 result.provider_message_id===event.p_provider_message_id&&result.event_type===event.p_event_type&&
 result.payload_sha256===event.p_payload_sha256&&isQrOrderId(result.queue_id))return 200;
 // An event may race the provider-acceptance commit. Do not acknowledge
 // unlinked events; provider retry/manual reconciliation is required.
 if(result?.code==="event_mismatch"||result?.code==="event_conflict"||result?.code==="invalid_event")return 409;
 return 503;
}
