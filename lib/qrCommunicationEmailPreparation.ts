// Internal, read-only preparation. No dispatch, provider credentials or
// durable send authorization. Treat the result as sensitive account data.
import { createHash } from "node:crypto";
import { prepareQrDocumentEmail,type QrDocumentEmailDraft } from "./qrCommunicationEmail";

export type QrEmailWork=Readonly<{queueId:string;orderId:string;recipientUserId:string}>;
export type QrEmailPreparationPort={
  readJob:(queueId:string)=>Promise<unknown>;
  readContact:(recipientUserId:string)=>Promise<{authUser:unknown;profile:unknown}>;
};
const envelopeVersion="artales-qr-resend-envelope-v1" as const;
// Proposed fixed ARTales sender identity. Domain and reply mailbox must be
// independently verified before any dispatch is enabled.
const from="ARTales <notifications@artales.net>";
const replyTo="info@artales.net";
type Prepared=Readonly<{
  queueId:string;orderId:string;recipientUserId:string;documentSha256:string;
  templateVersion:QrDocumentEmailDraft["templateVersion"];envelopeVersion:typeof envelopeVersion;
  emailConfirmedAt:string;observedAt:string;idempotencyKey:string;payloadJson:string;payloadSha256:string;
}>;
export type QrEmailPreparationOutcome={ok:true;prepared:Prepared}|
 {ok:false;reason:"invalid_email_job"|"recipient_review_required"|"contact_unavailable"|"job_unavailable"};
function record(raw:unknown):Record<string,unknown>|null{
  return typeof raw==="object"&&raw!==null&&!Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function instant(raw:unknown):number|null{
  if(typeof raw!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(raw))return null;
  const ms=Date.parse(raw);return Number.isFinite(ms)?ms:null;
}
// Conservative single-mailbox subset. Do not repair, trim, case-fold or
// silently select an alternative recipient. Unusual syntax requires review.
function singleEmail(raw:unknown):raw is string{
  if(typeof raw!=="string"||raw.length>254||!/^[\x21-\x7e]+$/.test(raw))return false;
  const parts=raw.split("@");
  if(parts.length!==2)return false;
  const [local,domain]=parts;
  if(!local||local.length>64||!/^[-A-Za-z0-9.!#$%&'*+/=?^_`{|}~]+$/.test(local)||
    local.startsWith(".")||local.endsWith(".")||local.includes(".."))return false;
  const labels=domain.split(".");
  return labels.length>=2&&labels.every(label=>/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(label))&&
    /^[A-Za-z0-9-]{2,63}$/.test(labels[labels.length-1]);
}
export function resolveQrEmailRecipient(expectedUserId:string,authRaw:unknown,profileRaw:unknown,observedAt:string):
 {ok:true;email:string;emailConfirmedAt:string}|{ok:false;reason:"recipient_review_required"}{
  const blocked={ok:false,reason:"recipient_review_required"} as const;
  const auth=record(authRaw),profile=record(profileRaw),now=instant(observedAt);
  if(!auth||!profile||now===null||auth.id!==expectedUserId||profile.id!==expectedUserId||
    profile.is_active!==true||auth.is_anonymous===true||auth.deleted_at||
    auth.new_email||auth.email_change||!singleEmail(auth.email)||profile.email!==auth.email||
    typeof auth.email_confirmed_at!=="string")return blocked;
  const confirmed=instant(auth.email_confirmed_at);
  if(confirmed===null||confirmed>now)return blocked;
  if(auth.banned_until!==undefined&&auth.banned_until!==null&&auth.banned_until!==""){
    const until=instant(auth.banned_until);
    if(until===null||until>now)return blocked;
  }
  return {ok:true,email:auth.email,emailConfirmedAt:auth.email_confirmed_at};
}
function escapeHtml(text:string):string{
  return text.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;")
    .replace(/"/g,"&quot;").replace(/'/g,"&#39;");
}
// Frozen v1 rendering uses the repository semantic palette (inverse, gold,
// warm paper and primary/secondary text); literal colors for mail clients.
// No remote images, tracking pixel, scripts, dynamic merchant or user name.
function renderMail(draft:QrDocumentEmailDraft):{text:string;html:string}{
  const cs=draft.locale==="cs";
  const label=cs?"Příloha":"Attachment",help=cs?"Potřebujete pomoci?":"Need help?";
  const text=draft.text.trimEnd()+"\n\n"+label+": "+draft.attachment.filename+"\n"+help+" "+replyTo+"\n";
  const paragraphs=draft.text.trimEnd().split("\n\n").map(p=>
    '<p style="margin:0 0 16px;line-height:1.55">'+escapeHtml(p).replace(/\n/g,"<br>")+"</p>").join("");
  const html=`<!doctype html><html lang="${draft.locale}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${escapeHtml(draft.subject)}</title></head>
<body style="margin:0;padding:0;background:#fdf3e2;color:#272827;font-family:Arial,Helvetica,sans-serif">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="background:#fdf3e2"><tr><td align="center" style="padding:24px 12px">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="max-width:600px;background:#fffaf0;border:1px solid #e0aa47">
<tr><td align="center" style="padding:28px 20px;background:#0f1315;color:#e0aa47;font-family:Georgia,serif;font-size:30px;font-weight:bold">ARTales</td></tr>
<tr><td style="padding:28px 24px;font-size:16px"><h1 style="font-size:23px;margin:0 0 20px;line-height:1.3">${escapeHtml(draft.subject)}</h1>${paragraphs}
<p style="padding:14px;background:#f3eadc;margin:12px 0 0;overflow-wrap:anywhere;line-height:1.5"><strong>${label}</strong><br>${escapeHtml(draft.attachment.filename)}</p></td></tr>
<tr><td style="padding:20px 24px;border-top:1px solid #e0aa47;color:#5f5247;font-size:14px;line-height:1.5">${help} <a href="mailto:${replyTo}" style="color:#272827">${replyTo}</a></td></tr>
</table></td></tr></table></body></html>`;
  return {text,html};
}
export async function prepareQrResendEmail(expected:QrEmailWork,port:QrEmailPreparationPort,
 observedAt:string):Promise<QrEmailPreparationOutcome>{
  let raw:unknown;
  try{raw=await port.readJob(expected.queueId);}catch{return {ok:false,reason:"job_unavailable"};}
  const draft=prepareQrDocumentEmail(raw,expected);
  if(!draft.ok)return draft;
  let contact:Awaited<ReturnType<QrEmailPreparationPort["readContact"]>>;
  try{contact=await port.readContact(draft.draft.recipientUserId);}catch{return {ok:false,reason:"contact_unavailable"};}
  const recipient=resolveQrEmailRecipient(expected.recipientUserId,contact.authUser,contact.profile,observedAt);
  if(!recipient.ok)return recipient;
  const d=draft.draft,body=renderMail(d);
  // Serialize once; future dispatch must pin these exact bytes, recheck the
  // recipient, and reuse the same immutable payload and request key.
  const payloadJson=JSON.stringify({from,to:[recipient.email],reply_to:replyTo,
    subject:d.subject,text:body.text,html:body.html,
    attachments:[{filename:d.attachment.filename,content:d.attachment.contentBase64}]});
  return {ok:true,prepared:Object.freeze({queueId:d.queueId,orderId:d.orderId,
    recipientUserId:d.recipientUserId,documentSha256:d.documentSha256,templateVersion:d.templateVersion,
    envelopeVersion,emailConfirmedAt:recipient.emailConfirmedAt,observedAt,
    idempotencyKey:"qr-document-email/v1/"+d.queueId,payloadJson,
    payloadSha256:createHash("sha256").update(payloadJson,"utf8").digest("hex")})};
}
