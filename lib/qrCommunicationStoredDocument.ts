// Read-only projection of an already stored customer document.
// Never regenerate the V1 copy, infer delivery or substitute current terms.
import { createHash } from "node:crypto";
import { isQrOrderId } from "./manualQrEconomicContract";
import { qrOrderDocumentFilename, QR_SELLER_ACCEPTANCE_FORMAT, QR_PAYMENT_RECEIPT_FORMAT,
  type QrOrderDocumentKind } from "./qrOrderDocuments";

export type StoredQrDocument=Readonly<{
  queueId:string;
  orderId:string;
  kind:QrOrderDocumentKind;
  locale:"cs"|"en";
  sourceSha256:string;
  documentSha256:string;
  documentFormat:typeof QR_SELLER_ACCEPTANCE_FORMAT|typeof QR_PAYMENT_RECEIPT_FORMAT;
  contentUtf8Hex:string;
  contentType:"text/plain; charset=utf-8";
  filename:string;
  materializedAt:string;
}>;
export type StoredQrDocumentFailure={ok:false;reason:"not_authenticated"|"inactive_account"|"order_not_found"|
  "communication_source_unavailable"|"document_queued"|"unknown_result"};
export type StoredQrDocumentOutcome={ok:true;document:StoredQrDocument}|StoredQrDocumentFailure;
const unknown={ok:false,reason:"unknown_result"} as const;
const digest=/^[a-f0-9]{64}$/;
function record(raw:unknown):Record<string,unknown>|null{
  return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function exactKeys(r:Record<string,unknown>,keys:readonly string[]){
  return Object.keys(r).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
function isDigest(raw:unknown):raw is string{return typeof raw==="string"&&digest.test(raw);}
export function storedQrDocumentDbKind(kind:QrOrderDocumentKind):"seller_acceptance"|"verified_payment"|null{
  return kind==="seller-acceptance"?"seller_acceptance":kind==="payment-receipt"?"verified_payment":null;
}
export function parseStoredQrDocument(raw:unknown,orderId:string,kind:QrOrderDocumentKind):StoredQrDocumentOutcome{
  const r=record(raw),dbKind=storedQrDocumentDbKind(kind);
  if(!isQrOrderId(orderId)||!dbKind||!r)return unknown;
  if(r.ok===false&&exactKeys(r,["ok","code"])&&
    (r.code==="order_not_found"||r.code==="communication_source_unavailable"||r.code==="document_queued"))
    return {ok:false,reason:r.code};
  const canonicalOrderId=orderId.toLowerCase();
  const format=kind==="seller-acceptance"?QR_SELLER_ACCEPTANCE_FORMAT:QR_PAYMENT_RECEIPT_FORMAT;
  if(!exactKeys(r,["ok","code","queue_id","order_id","kind","locale","source_sha256","document_format",
      "document_sha256","content_utf8_hex","materialized_at","content_type"])||
    r.ok!==true||r.code!=="document_materialized"||r.order_id!==canonicalOrderId||r.kind!==dbKind||
    !isQrOrderId(r.queue_id)||r.queue_id!==r.queue_id.toLowerCase()||(r.locale!=="cs"&&r.locale!=="en")||
    !isDigest(r.source_sha256)||!isDigest(r.document_sha256)||r.document_format!==format||
    r.content_type!=="text/plain; charset=utf-8"||typeof r.materialized_at!=="string"||
    !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(r.materialized_at)||
    !Number.isFinite(Date.parse(r.materialized_at))||
    typeof r.content_utf8_hex!=="string"||r.content_utf8_hex.length<2||r.content_utf8_hex.length>8388608||
    r.content_utf8_hex.length%2!==0||!/^[a-f0-9]+$/.test(r.content_utf8_hex))return unknown;
  const bytes=Buffer.from(r.content_utf8_hex,"hex");
  if(createHash("sha256").update(bytes).digest("hex")!==r.document_sha256)return unknown;
  try{
    const body=new TextDecoder("utf-8",{fatal:true,ignoreBOM:true}).decode(bytes);
    if(body.includes("\0"))return unknown;
  }catch{return unknown;}
  // Keep the stored hex byte-for-byte, including original line endings and
  // any Unicode characters. No current merchant data or renderer is consulted.
  return {ok:true,document:Object.freeze({
    queueId:r.queue_id,orderId:canonicalOrderId,kind,locale:r.locale,
    sourceSha256:r.source_sha256,documentSha256:r.document_sha256,documentFormat:format,
    contentUtf8Hex:r.content_utf8_hex,contentType:"text/plain; charset=utf-8",
    filename:qrOrderDocumentFilename(canonicalOrderId,kind),materializedAt:r.materialized_at,
  })};
}
