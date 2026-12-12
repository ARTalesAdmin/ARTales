// Existing order scope, max two jobs. A recorded attempt is never retried.
import {isQrOrderId} from "./manualQrEconomicContract";
import {parseQrDocumentPage} from "./qrCommunicationBatch";
import {type QrEmailWork} from "./qrCommunicationEmailPreparation";
import {type QrEmailDispatchOutcome} from "./qrCommunicationEmailDispatch";
export type QrEmailOrderOutcome={ok:true;attempted:number;accepted:number;deferred:number}|
 {ok:false;reason:"disabled"|"invalid_request"|"discovery_unavailable"};
export type QrEmailOrderPort={
 list:()=>Promise<unknown>;
 pin:(work:QrEmailWork)=>Promise<{ok:boolean}>;
 dispatch:(work:QrEmailWork)=>Promise<QrEmailDispatchOutcome>;
};
export async function processQrEmailOrder(orderId:string,enabled:boolean,port:QrEmailOrderPort):Promise<QrEmailOrderOutcome>{
 if(!enabled)return {ok:false,reason:"disabled"};
 if(!isQrOrderId(orderId))return {ok:false,reason:"invalid_request"};
 let page:ReturnType<typeof parseQrDocumentPage>;
 try{page=parseQrDocumentPage(await port.list(),2,null);}catch{return {ok:false,reason:"discovery_unavailable"};}
 if(!page||page.next!==null||page.items.some(item=>item.orderId!==orderId.toLowerCase())||
   new Set(page.items.map(item=>item.recipientUserId)).size>1)return {ok:false,reason:"discovery_unavailable"};
 let accepted=0;
 for(const {queueId,orderId,recipientUserId} of page.items){
   const work={queueId,orderId,recipientUserId};
   try{
     if(!(await port.pin(work)).ok)continue;
     const result=await port.dispatch(work);
     if(result.ok&&result.outcome==="provider_accepted")accepted++;
   }catch{/* preserve durable evidence; no inferred success */}
 }
 return {ok:true,attempted:page.items.length,accepted,deferred:page.items.length-accepted};
}
