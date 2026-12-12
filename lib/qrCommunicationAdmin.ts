// Read-only administrator projection and bounded manual attestations.
import { isQrOrderId } from "./manualQrEconomicContract";
export const qrReviewKinds=["provider_reviewed","alternate_copy_provided","contact_required"] as const;
export type QrReviewKind=typeof qrReviewKinds[number];
export const qrReviewLabels:Record<QrReviewKind,string>={
 provider_reviewed:"Prověřeno u poskytovatele",alternate_copy_provided:"Kopie poskytnuta jinou cestou",contact_required:"Nutný kontakt se zákazníkem",
};
const outcomes=["unconfirmed","unknown","not_sent","provider_accepted"] as const;
type AttemptOutcome=typeof outcomes[number];
function obj(raw:unknown):Record<string,unknown>{
 if(!raw||typeof raw!=="object"||Array.isArray(raw))throw Error("Invalid communication evidence");
 return raw as Record<string,unknown>;
}
function keys(r:Record<string,unknown>,allowed:readonly string[]){
 if(Object.keys(r).length!==allowed.length||!allowed.every(k=>Object.hasOwn(r,k)))throw Error("Invalid communication fields");
}
function id(v:unknown){if(!isQrOrderId(v))throw Error("Invalid identity");return v;}
function stamp(v:unknown){
 if(typeof v!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(v)||!Number.isFinite(Date.parse(v)))throw Error("Invalid time");
 return v;
}
function maybeStamp(v:unknown){return v===null?null:stamp(v);}
function bool(v:unknown){if(typeof v!=="boolean")throw Error("Invalid observation");return v;}
function count(v:unknown){if(typeof v!=="number"||!Number.isSafeInteger(v)||v<0)throw Error("Invalid count");return v;}
export function isQrReviewKind(v:unknown):v is QrReviewKind{return qrReviewKinds.includes(v as QrReviewKind);}
export function isQrReviewReference(v:unknown):v is string{return typeof v==="string"&&/^[A-Za-z0-9][A-Za-z0-9._:/-]{0,119}$/.test(v);}
export function parseQrOrderCommunication(raw:unknown,orderId:string){
 const r=obj(raw);keys(r,["ok","order_id","items"]);
 if(r.ok!==true||r.order_id!==orderId||!Array.isArray(r.items)||r.items.length>2)throw Error("Communication unavailable");
 const seen=new Set<string>(),kinds=new Set<string>();
 return r.items.map((raw:unknown)=>{
  const m=obj(raw);keys(m,["queue_id","kind","locale","queued_at","document_ready","job_ready","pinned_at","attempt_started_at","attempt_outcome","provider_message_id","delivery","review_count","reviews"]);
  const queueId=id(m.queue_id);
  if(seen.has(queueId)||(m.kind!=="seller_acceptance"&&m.kind!=="verified_payment")||kinds.has(m.kind)||(m.locale!=="cs"&&m.locale!=="en"))throw Error("Invalid communication identity");
  seen.add(queueId);kinds.add(m.kind);
  const queuedAt=stamp(m.queued_at),documentReady=bool(m.document_ready),jobReady=bool(m.job_ready),
   pinnedAt=maybeStamp(m.pinned_at),attemptStartedAt=maybeStamp(m.attempt_started_at);
  if(m.attempt_outcome!==null&&!outcomes.includes(m.attempt_outcome as AttemptOutcome))throw Error("Invalid attempt");
  const attemptOutcome=m.attempt_outcome as AttemptOutcome|null;
  const providerId=m.provider_message_id===null?null:id(m.provider_message_id);
  if((jobReady&&!documentReady)||(pinnedAt&&!jobReady)||(attemptStartedAt&&!pinnedAt)||
   Boolean(attemptStartedAt)!==Boolean(attemptOutcome)||(attemptOutcome==="provider_accepted")!==Boolean(providerId))throw Error("Inconsistent communication");
  let delivery:null|{eventCount:number;sent:boolean;delivered:boolean;deliveredAt:string|null;delayed:boolean;adverse:boolean;lastAt:string|null}=null;
  if(m.delivery!==null){
   const d=obj(m.delivery);keys(d,["queue_id","attempt_id","attempt_outcome","provider_message_id","event_count","sent_observed","delivery_observed","delivery_first_at","delay_observed","adverse_observed","last_event_at"]);
   if(!attemptOutcome||d.queue_id!==queueId||d.attempt_outcome!==attemptOutcome||d.provider_message_id!==providerId)throw Error("Mismatched delivery");
   id(d.attempt_id);
   delivery={eventCount:count(d.event_count),sent:bool(d.sent_observed),delivered:bool(d.delivery_observed),
    deliveredAt:maybeStamp(d.delivery_first_at),delayed:bool(d.delay_observed),adverse:bool(d.adverse_observed),lastAt:maybeStamp(d.last_event_at)};
   if(delivery.delivered!==Boolean(delivery.deliveredAt)||(delivery.eventCount>0)!==Boolean(delivery.lastAt)||
    (!providerId&&delivery.eventCount>0)||(!delivery.eventCount&&(delivery.sent||delivery.delivered||delivery.delayed||delivery.adverse)))throw Error("Inconsistent delivery");
  }
  if(Boolean(delivery)!==Boolean(attemptOutcome))throw Error("Missing attempt projection");
  const reviewCount=count(m.review_count);
  if(!Array.isArray(m.reviews)||m.reviews.length!==Math.min(reviewCount,10)||(!jobReady&&reviewCount))throw Error("Invalid review history");
  const reviewIds=new Set<string>();
  const reviews=m.reviews.map((raw:unknown)=>{
   const v=obj(raw);keys(v,["id","actor_id","review_kind","evidence_ref","recorded_at"]);
   const reviewId=id(v.id);
   if(reviewIds.has(reviewId)||!isQrReviewKind(v.review_kind)||!isQrReviewReference(v.evidence_ref))throw Error("Invalid review");
   reviewIds.add(reviewId);
   return {id:reviewId,actorId:id(v.actor_id),kind:v.review_kind,reference:v.evidence_ref,recordedAt:stamp(v.recorded_at)};
  });
  return {queueId,kind:m.kind,locale:m.locale,queuedAt,documentReady,jobReady,pinnedAt,attemptStartedAt,attemptOutcome,providerId,delivery,reviewCount,reviews};
 });
}
export function parseQrManualReviewAck(raw:unknown,queueId:string,kind:QrReviewKind){
 const r=obj(raw);keys(r,["ok","code","queue_id","review_id","review_kind","recorded_at"]);
 if(r.ok!==true||r.code!=="manual_review_recorded"||r.queue_id!==queueId||r.review_kind!==kind)throw Error("Review unconfirmed");
 return {id:id(r.review_id),recordedAt:stamp(r.recorded_at)};
}
