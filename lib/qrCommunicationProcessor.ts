// Internal application bridge between a trusted queue event and the existing
// immutable document store. No scheduler, public action or economic effect.
import { isQrOrderId } from "./manualQrEconomicContract";
import { materializeQrCommunicationV1,type MaterializedQrCommunication } from "./qrCommunicationMaterialization";

export type QrDocumentWorkItem=Readonly<{queueId:string;orderId:string;recipientUserId:string}>;
export type QrDocumentStoreInput=Readonly<{
  p_queue_id:string;p_order_id:string;p_recipient_user_id:string;p_source_sha256:string;
  p_document_format:string;p_content_utf8_hex:string;p_document_sha256:string;
}>;
export type QrDocumentWorkPort={
  read:(queueId:string)=>Promise<unknown>;
  store:(input:QrDocumentStoreInput)=>Promise<unknown>;
};
type Failure="invalid_work_item"|"source_unavailable"|"invalid_queue_source"|
  "source_mismatch"|"invalid_document"|"document_conflict"|"unknown_result";
export type QrDocumentWorkOutcome=
  {ok:true;queueId:string;orderId:string;documentSha256:string;materializedAt:string}|
  {ok:false;reason:Failure};
function object(raw:unknown):Record<string,unknown>|null{
  return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function keys(r:Record<string,unknown>,expected:readonly string[]){
  return Object.keys(r).length===expected.length&&expected.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
function uuid(raw:unknown):raw is string{return isQrOrderId(raw)&&raw===raw.toLowerCase();}
function time(raw:unknown):number|null{
  if(typeof raw!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(raw))return null;
  const ms=Date.parse(raw);return Number.isFinite(ms)?ms:null;
}
function acknowledge(raw:unknown,d:MaterializedQrCommunication,queuedAt:number):QrDocumentWorkOutcome{
  const r=object(raw);
  if(r&&r.ok===false&&keys(r,["ok","code"])&&
    (r.code==="source_mismatch"||r.code==="invalid_document"||r.code==="document_conflict"))
    return {ok:false,reason:r.code};
  if(!r||!keys(r,["ok","code","queue_id","order_id","source_sha256","document_format","document_sha256","materialized_at"])||
    r.ok!==true||r.code!=="document_materialized"||r.queue_id!==d.queueId||r.order_id!==d.orderId||
    r.source_sha256!==d.sourceSha256||r.document_format!==d.documentFormat||r.document_sha256!==d.documentSha256||
    typeof r.materialized_at!=="string")return {ok:false,reason:"unknown_result"};
  const at=time(r.materialized_at);
  if(at===null||at<queuedAt)return {ok:false,reason:"unknown_result"};
  return {ok:true,queueId:d.queueId,orderId:d.orderId,documentSha256:d.documentSha256,materializedAt:r.materialized_at};
}

// The item must come from trusted internal discovery, never request JSON.
// Only the existing immutable document RPC is allowed to perform a write.
export async function processQrDocument(item:QrDocumentWorkItem,port:QrDocumentWorkPort):Promise<QrDocumentWorkOutcome>{
  if(!uuid(item.queueId)||!uuid(item.orderId)||!uuid(item.recipientUserId))return {ok:false,reason:"invalid_work_item"};
  const expected={queueId:item.queueId,orderId:item.orderId,recipientUserId:item.recipientUserId};
  try{
    const source=await port.read(expected.queueId);
    if(source===null)return {ok:false,reason:"source_unavailable"};
    const parsed=materializeQrCommunicationV1(source,expected);
    if(!parsed.ok)return parsed;
    const queuedAt=time(object(source)?.queued_at);
    if(queuedAt===null)return {ok:false,reason:"invalid_queue_source"};
    const d=parsed.document;
    const result=await port.store({
      p_queue_id:d.queueId,p_order_id:d.orderId,p_recipient_user_id:d.recipientUserId,
      p_source_sha256:d.sourceSha256,p_document_format:d.documentFormat,
      p_content_utf8_hex:d.contentUtf8Hex,p_document_sha256:d.documentSha256,
    });
    return acknowledge(result,d,queuedAt);
  }catch{
    // A write may have committed even if its response was lost. Report
    // unknown; the next authorized retry uses the same immutable queue ID.
    return {ok:false,reason:"unknown_result"};
  }
}
