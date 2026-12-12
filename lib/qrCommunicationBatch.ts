// Bounded internal sweep page, not a scheduler, lease or delivery operation.
import { isQrOrderId } from "./manualQrEconomicContract";
import { processQrDocument,type QrDocumentWorkItem,type QrDocumentWorkPort,type QrDocumentWorkOutcome } from "./qrCommunicationProcessor";

export type QrDocumentCursor=Readonly<{queuedAt:string;queueId:string}>;
type Work=Readonly<QrDocumentWorkItem & {queuedAt:string}>;
type Page=Readonly<{items:readonly Work[];next:QrDocumentCursor|null}>;
export type QrDocumentBatchPort=QrDocumentWorkPort & {
  list:(limit:number,after:QrDocumentCursor|null)=>Promise<unknown>;
};
export type QrDocumentBatchOutcome=
  {ok:true;attempted:number;materialized:number;unconfirmed:number;next:QrDocumentCursor|null;
    results:readonly {queueId:string;outcome:QrDocumentWorkOutcome}[]}|
  {ok:false;reason:"invalid_request"|"discovery_unavailable"};
function object(raw:unknown):Record<string,unknown>|null{
  return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function keys(r:Record<string,unknown>,expected:readonly string[]){
  return Object.keys(r).length===expected.length&&expected.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
function uuid(raw:unknown):raw is string{return isQrOrderId(raw)&&raw===raw.toLowerCase();}
function timestamp(raw:unknown):raw is string{
  if(typeof raw!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z$/.test(raw))return false;
  const ms=Date.parse(raw);
  return Number.isFinite(ms)&&new Date(ms).toISOString().slice(0,23)===raw.slice(0,23);
}
function validCursor(raw:unknown):raw is QrDocumentCursor{
  const c=object(raw);
  return !!c&&keys(c,["queuedAt","queueId"])&&timestamp(c.queuedAt)&&uuid(c.queueId);
}
function validRequest(limit:number,after:QrDocumentCursor|null){
  return Number.isInteger(limit)&&limit>=1&&limit<=50&&(after===null||validCursor(after));
}
function greater(a:QrDocumentCursor,b:QrDocumentCursor){
  return a.queuedAt>b.queuedAt||(a.queuedAt===b.queuedAt&&a.queueId>b.queueId);
}
export function parseQrDocumentPage(raw:unknown,limit:number,after:QrDocumentCursor|null):Page|null{
  const r=object(raw);
  if(!validRequest(limit,after)||!r||!keys(r,["ok","items","has_more"])||r.ok!==true||
    typeof r.has_more!=="boolean"||!Array.isArray(r.items)||r.items.length>limit||
    (r.has_more&&r.items.length!==limit))return null;
  const items:Work[]=[];const seen=new Set<string>();
  let cursor=after;
  for(const entry of r.items){
    const e=object(entry);
    if(!e||!keys(e,["queue_id","order_id","recipient_user_id","queued_at"])||
      !uuid(e.queue_id)||!uuid(e.order_id)||!uuid(e.recipient_user_id)||!timestamp(e.queued_at)||seen.has(e.queue_id))return null;
    const position={queueId:e.queue_id,queuedAt:e.queued_at};
    if(cursor&&!greater(position,cursor))return null;
    cursor=position;seen.add(e.queue_id);
    items.push(Object.freeze({...position,orderId:e.order_id,recipientUserId:e.recipient_user_id}));
  }
  return Object.freeze({items:Object.freeze(items),next:r.has_more&&cursor?Object.freeze(cursor):null});
}
// At most one page per call, sequential processing. A failed item stays
// pending; the next cursor permits other items to proceed in this sweep.
// A future authorized caller starts a new sweep at null to retry outstanding
// items. No automatic retry loop, delivery claim or mutable queue state.
export async function processQrDocumentBatch(limit:number,after:QrDocumentCursor|null,port:QrDocumentBatchPort):Promise<QrDocumentBatchOutcome>{
  if(!validRequest(limit,after))return {ok:false,reason:"invalid_request"};
  let page:Page|null;
  try{page=parseQrDocumentPage(await port.list(limit,after),limit,after);}
  catch{return {ok:false,reason:"discovery_unavailable"};}
  if(!page)return {ok:false,reason:"discovery_unavailable"};
  const results:{queueId:string;outcome:QrDocumentWorkOutcome}[]=[];
  let materialized=0;
  for(const item of page.items){
    const outcome=await processQrDocument(item,port);
    if(outcome.ok)materialized++;
    results.push({queueId:item.queueId,outcome});
  }
  return {ok:true,attempted:results.length,materialized,unconfirmed:results.length-materialized,next:page.next,results};
}

// A checkout or admin payment callback may process only this order's two
// possible documents. Reject an inconsistent discovery response before
// any source read or storage, even if the privileged transport is faulty.
export async function processQrOrderDocuments(orderId:string,port:QrDocumentBatchPort):Promise<QrDocumentBatchOutcome>{
  if(!isQrOrderId(orderId))return {ok:false,reason:"invalid_request"};
  const canonical=orderId.toLowerCase();
  return processQrDocumentBatch(2,null,{
    ...port,
    async list(limit,after){
      const raw=await port.list(limit,after);
      const page=parseQrDocumentPage(raw,2,null);
      if(!page||page.next!==null||page.items.some(item=>item.orderId!==canonical)||
        new Set(page.items.map(item=>item.recipientUserId)).size>1)
        throw new Error("Invalid order document discovery");
      return raw;
    },
  });
}
