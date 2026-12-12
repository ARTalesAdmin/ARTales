// Pure Node-side materialization of an authoritative queued QR source.
// No network, database, clock, mail, Inbox or customer action. The expected
// identity must be derived from a trusted queue read, never browser input.
// The SHA-256 checks byte integrity, not the authenticity of arbitrary input.
import { createHash } from "node:crypto";
import { isQrOrderId } from "./manualQrEconomicContract";
import { parseQrSellerAcceptance,parseQrPaymentReceipt,renderQrSellerAcceptanceV1,
  renderQrPaymentReceiptV1,qrOrderDocumentFilename,QR_SELLER_ACCEPTANCE_FORMAT,
  QR_PAYMENT_RECEIPT_FORMAT,type QrOrderDocumentKind } from "./qrOrderDocuments";

export const QR_COMMUNICATION_SOURCE_FORMAT="artales-qr-communication-source-v1";
export const QR_COMMUNICATION_TXT_CONTENT_TYPE="text/plain; charset=utf-8";
const MAX_SOURCE_BYTES=4*1024*1024;
type QueueIdentity=Readonly<{queueId:string;orderId:string;recipientUserId:string}>;
export type MaterializedQrCommunication=Readonly<QueueIdentity & {
  kind:"seller_acceptance"|"verified_payment";
  locale:"cs"|"en";
  sourceSha256:string;
  documentFormat:typeof QR_SELLER_ACCEPTANCE_FORMAT|typeof QR_PAYMENT_RECEIPT_FORMAT;
  acceptanceId:string;
  receiptId:string|null;
  contentType:typeof QR_COMMUNICATION_TXT_CONTENT_TYPE;
  filename:string;
  contentUtf8Hex:string;
  documentSha256:string;
}>;
type Outcome={ok:true;document:MaterializedQrCommunication}|{ok:false;reason:"invalid_queue_source"};
const invalid={ok:false,reason:"invalid_queue_source"} as const;
const digest=/^[a-f0-9]{64}$/;
function sha(bytes:Uint8Array){return createHash("sha256").update(bytes).digest("hex");}
function record(raw:unknown):Record<string,unknown>|null{
  return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function exactKeys(r:Record<string,unknown>,keys:readonly string[]){
  return Object.keys(r).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
function uuid(raw:unknown):raw is string{return isQrOrderId(raw)&&raw===raw.toLowerCase();}
function time(raw:unknown):number|null{
  if(typeof raw!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(raw))return null;
  const ms=Date.parse(raw);return Number.isFinite(ms)?ms:null;
}
function bytes(hex:unknown):Buffer|null{
  if(typeof hex!=="string"||hex.length===0||hex.length>MAX_SOURCE_BYTES*2||
    hex.length%2!==0||!/^[a-f0-9]+$/.test(hex))return null;
  return Buffer.from(hex,"hex");
}
export function materializeQrCommunicationV1(raw:unknown,expected:QueueIdentity):Outcome{
  const q=record(raw);
  if(!q||!exactKeys(q,["id","order_id","recipient_user_id","kind","acceptance_id","receipt_id","locale",
    "source_format","document_format","source_utf8_hex","source_sha256","queued_at"])||
    !uuid(expected.queueId)||!uuid(expected.orderId)||!uuid(expected.recipientUserId)||
    q.id!==expected.queueId||q.order_id!==expected.orderId||q.recipient_user_id!==expected.recipientUserId||
    !uuid(q.acceptance_id)||(q.locale!=="cs"&&q.locale!=="en")||
    q.source_format!==QR_COMMUNICATION_SOURCE_FORMAT||typeof q.source_sha256!=="string"||!digest.test(q.source_sha256))return invalid;
  const source=bytes(q.source_utf8_hex),queuedAt=time(q.queued_at);
  if(!source||queuedAt===null||sha(source)!==q.source_sha256)return invalid;
  // Check the exact stored bytes BEFORE parsing. Re-serializing JSON changes
  // its evidence identity. Reject invalid UTF-8 rather than inserting U+FFFD.
  let decoded:unknown;
  try{decoded=JSON.parse(new TextDecoder("utf-8",{fatal:true,ignoreBOM:true}).decode(source));}
  catch{return invalid;}
  let kind:MaterializedQrCommunication["kind"],format:MaterializedQrCommunication["documentFormat"];
  let receiptId:string|null,filenameKind:QrOrderDocumentKind,body:string;
  if(q.kind==="seller_acceptance"&&q.document_format===QR_SELLER_ACCEPTANCE_FORMAT&&q.receipt_id===null){
    const p=parseQrSellerAcceptance(decoded,expected.orderId);
    if(!p.ok||p.acceptance.acceptanceId!==q.acceptance_id||p.acceptance.acknowledgement.review.locale!==q.locale||
      queuedAt<Date.parse(p.acceptance.acceptedAt))return invalid;
    kind=q.kind;format=QR_SELLER_ACCEPTANCE_FORMAT;receiptId=null;filenameKind="seller-acceptance";
    body=renderQrSellerAcceptanceV1(p.acceptance);
  }else if(q.kind==="verified_payment"&&q.document_format===QR_PAYMENT_RECEIPT_FORMAT&&uuid(q.receipt_id)){
    const p=parseQrPaymentReceipt(decoded,expected.orderId);
    if(!p.ok||p.receipt.receiptId!==q.receipt_id||p.receipt.sellerAcceptance.acceptanceId!==q.acceptance_id||
      p.receipt.sellerAcceptance.acknowledgement.review.locale!==q.locale||queuedAt<Date.parse(p.receipt.issuedAt))return invalid;
    kind=q.kind;format=QR_PAYMENT_RECEIPT_FORMAT;receiptId=q.receipt_id;filenameKind="payment-receipt";
    body=renderQrPaymentReceiptV1(p.receipt);
  }else return invalid;
  const content=Buffer.from(body,"utf8");
  // Immutable strings allow exact binary transport/storage without a mutable
  // byte array. A later trusted persistence step must bind both digests to
  // this queue event, keep these bytes, and reject a conflicting second write.
  return {ok:true,document:Object.freeze({...expected,kind,locale:q.locale,
    sourceSha256:q.source_sha256,documentFormat:format,acceptanceId:q.acceptance_id,receiptId,
    contentType:QR_COMMUNICATION_TXT_CONTENT_TYPE,filename:qrOrderDocumentFilename(expected.orderId,filenameKind),
    contentUtf8Hex:content.toString("hex"),documentSha256:sha(content)})};
}
