import {isInboxId} from "./inboxContract";
import {isChoice,type Choice} from "./reconciliationContract";
export const careKinds=["prepared","sent_attested","delivery_attested","contact_failed","reply_received","review_extended","review_completed"] as const;
export type CareKind=typeof careKinds[number];
export type CareState=CareKind|"contact_required";
export type CareLocale="cs"|"en";
export function isCareKind(v:unknown):v is CareKind{return typeof v==="string"&&careKinds.includes(v as CareKind);}
export function normalizeCareLocale(v:unknown):CareLocale{return v==="cs"?"cs":"en";}
export function careDraft(locale:CareLocale){
  return locale==="cs"?{subject:"ARTales – dotaz k platbě",body:"Dobrý den,\n\npotřebujeme s vámi upřesnit jednu z vašich plateb. Odpovězte prosím na tento e-mail. Zprávy najdete také ve svém účtu: https://artales.net/account/inbox\n\nNeposílejte nám citlivé bankovní údaje. Tento e-mail nepotvrzuje vrácení peněz.\n\nDěkujeme za spolupráci.\nTým ARTales"}:
    {subject:"ARTales – payment question",body:"Hello,\n\nWe need to clarify one of your payments. Please reply to this email. You can also find your messages in your account: https://artales.net/account/inbox\n\nPlease do not send sensitive banking information. This email does not confirm a refund.\n\nThank you for your cooperation.\nThe ARTales team"};
}
function row(v:unknown):Record<string,unknown>{if(!v||typeof v!=="object"||Array.isArray(v))throw new Error("Invalid care response");return v as Record<string,unknown>;}
function id(v:unknown){if(!isInboxId(v))throw new Error("Invalid care identity");return v;}
function count(v:unknown){if(typeof v!=="string"||!/^\d+$/.test(v)||!Number.isSafeInteger(Number(v)))throw new Error("Invalid care count");return Number(v);}
function rev(v:unknown){if(typeof v!=="number"||!Number.isSafeInteger(v)||v<0)throw new Error("Invalid care revision");return v;}
function str(v:unknown){if(typeof v!=="string"||!v)throw new Error("Invalid care value");return v;}
function optional(v:unknown){return v===null?null:str(v);}
function customerChoice(v:unknown):Choice|null{if(v===null)return null;if(!isChoice(v))throw new Error("Invalid customer choice");return v;}
function state(v:unknown):CareState{if(v!=="contact_required"&&!isCareKind(v))throw new Error("Invalid care state");return v;}
function date(v:unknown){const s=str(v);if(!Number.isFinite(Date.parse(s)))throw new Error("Invalid care date");return s;}
function optionalDate(v:unknown){return v===null?null:date(v);}
function locale(v:unknown):CareLocale{if(v!=="cs"&&v!=="en")throw new Error("Invalid care language");return v;}
export function parseCareQueue(v:unknown){
  const r=row(v);if(r.ok!==true||!Array.isArray(r.tasks)||r.tasks.length>40)throw new Error("Care queue unavailable");
  const open=count(r.open_count),closed=count(r.closed_count),overdue=count(r.overdue_count),waiting=count(r.waiting_count);
  const missingNotice=count(r.missing_notice_count),unavailableContact=count(r.unavailable_contact_count),missingTask=count(r.missing_task_count),membershipRestore=count(r.membership_restore_count);
  if(overdue>open||waiting>open||missingNotice>open||unavailableContact>open||membershipRestore>open)throw new Error("Invalid care counters");
  return {open,closed,overdue,waiting,missingNotice,unavailableContact,missingTask,membershipRestore,tasks:r.tasks.map(value=>{
    const t=row(value);
    if(typeof t.overdue!=="boolean"||typeof t.notice_exists!=="boolean"||typeof t.contact_available!=="boolean"||typeof t.membership_ready_to_restore!=="boolean")throw new Error("Invalid care flags");
    const dueAt=optionalDate(t.review_due_at);
    if(t.overdue&&!dueAt)throw new Error("Overdue without review date");
    return {id:id(t.id),caseId:id(t.case_id),state:state(t.state),reason:str(t.reason),dueAt,overdue:t.overdue,customerChoice:customerChoice(t.customer_choice),membershipReadyToRestore:t.membership_ready_to_restore,
      noticeExists:t.notice_exists,contactAvailable:t.contact_available,createdAt:date(t.created_at),revision:rev(t.revision)};})};
}
export function parseCareDetail(v:unknown,taskId:string){
  const r=row(v);if(r.ok!==true||r.task_id!==taskId||!Array.isArray(r.events)||r.events.length>100||
    typeof r.draft_recipient_matches!=="boolean"||typeof r.economic_closed!=="boolean"||typeof r.membership_pending!=="boolean")throw new Error("Care task unavailable");
  const draftLocale=r.draft_locale===null?null:locale(r.draft_locale);
  if(draftLocale===null?r.draft_template_version!==null:r.draft_template_version!==1)throw new Error("Invalid care template");
  return {id:id(r.task_id),caseId:id(r.case_id),reason:str(r.reason),state:state(r.state),revision:rev(r.revision),
    dueAt:optionalDate(r.review_due_at),customerChoice:customerChoice(r.customer_choice),preferredLocale:locale(r.preferred_locale),draftLocale,recipient:optional(r.recipient),
    draftRecipientMatches:r.draft_recipient_matches,economicClosed:r.economic_closed,membershipPending:r.membership_pending,
    events:r.events.map(value=>{const e=row(value);if(!isCareKind(e.kind))throw new Error("Invalid care event");return {
      id:id(e.id),revision:rev(e.revision),kind:e.kind,actorId:id(e.actor_id),evidenceRef:optional(e.evidence_ref),
      observedAt:optionalDate(e.observed_at),locale:e.locale===null?null:locale(e.locale),recordedAt:date(e.recorded_at),
      dueAt:optionalDate(e.review_due_at)};})};
}
export function parseCareEvent(v:unknown,eventId:string,kind:CareKind,expectedRevision:number){
  const r=row(v);if(r.ok!==true||r.event_id!==eventId||r.kind!==kind||r.revision!==expectedRevision+1)throw new Error("Care event not confirmed");
  return {id:eventId,revision:expectedRevision+1,kind};
}
export function parseCareObservedAt(v:unknown){
  // UI explicitly labels this field UTC. Never interpret local browser time as UTC silently.
  if(typeof v!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?$/.test(v))return null;
  const normalized=v.length===16?v+":00":v;
  const d=new Date(normalized+"Z");
  return Number.isFinite(d.getTime())&&d.toISOString().slice(0,19)===normalized?d.toISOString():null;
}

export function parseCareTaskForCase(v:unknown){
  const r=row(v);if(r.ok!==true)throw new Error("Care task unavailable");
  return r.task_id===null?null:id(r.task_id);
}
