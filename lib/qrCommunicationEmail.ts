// Provider-independent, read-only preparation of the original TXT attachment.
// No recipient address, sender credentials, provider request or delivery evidence.
import { isQrOrderId } from "./manualQrEconomicContract";
import { parseStoredQrDocument } from "./qrCommunicationStoredDocument";

export const QR_DOCUMENT_EMAIL_TEMPLATE="artales-qr-document-email-v1";
export type QrDocumentEmailDraft=Readonly<{
  queueId:string;orderId:string;recipientUserId:string;templateVersion:typeof QR_DOCUMENT_EMAIL_TEMPLATE;
  documentSha256:string;locale:"cs"|"en";subject:string;text:string;
  attachment:Readonly<{filename:string;contentType:"text/plain; charset=utf-8";contentBase64:string}>;
}>;
type Outcome={ok:true;draft:QrDocumentEmailDraft}|{ok:false;reason:"invalid_email_job"};
const invalid={ok:false,reason:"invalid_email_job"} as const;
function record(raw:unknown):Record<string,unknown>|null{
  return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function exactKeys(r:Record<string,unknown>,keys:readonly string[]){
  return Object.keys(r).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
export function prepareQrDocumentEmail(raw:unknown,expected:Readonly<{queueId:string;orderId:string;recipientUserId:string}>):Outcome{
  const r=record(raw);
  if(!r||!exactKeys(r,["ok","code","queue_id","order_id","recipient_user_id","template_version","queued_at","document"])||
    r.ok!==true||r.code!=="email_job_awaiting_recipient"||r.template_version!==QR_DOCUMENT_EMAIL_TEMPLATE||
    !isQrOrderId(expected.queueId)||!isQrOrderId(expected.orderId)||!isQrOrderId(expected.recipientUserId)||
    r.queue_id!==expected.queueId||r.order_id!==expected.orderId||r.recipient_user_id!==expected.recipientUserId)
    return invalid;
  const source=record(r.document);
  const kind=source?.kind==="seller_acceptance"?"seller-acceptance":source?.kind==="verified_payment"?"payment-receipt":null;
  if(!kind)return invalid;
  const p=parseStoredQrDocument(source,expected.orderId,kind);
  if(!p.ok||p.document.queueId!==expected.queueId||r.queued_at!==p.document.materializedAt)return invalid;
  const d=p.document,cs=d.locale==="cs",paid=kind==="payment-receipt";
  const subject=cs?(paid?"ARTales – potvrzení ověřené platby":"ARTales – potvrzení přijetí objednávky"):
    (paid?"ARTales – verified payment confirmation":"ARTales – order acceptance confirmation");
  const text=cs?"Dobrý den,\n\nv příloze naleznete uloženou kopii potvrzení k objednávce "+d.orderId+
    ". Uchovejte si ji pro vlastní potřebu.\n\nARTales\n":
    "Hello,\n\nPlease find attached the stored confirmation for order "+d.orderId+
    ". You can keep a copy for your records.\n\nARTales\n";
  return {ok:true,draft:Object.freeze({queueId:expected.queueId,orderId:expected.orderId,
    recipientUserId:expected.recipientUserId,templateVersion:QR_DOCUMENT_EMAIL_TEMPLATE,
    documentSha256:d.documentSha256,locale:d.locale,subject,text,
    attachment:Object.freeze({filename:d.filename,contentType:d.contentType,
      contentBase64:Buffer.from(d.contentUtf8Hex,"hex").toString("base64")})})};
}
