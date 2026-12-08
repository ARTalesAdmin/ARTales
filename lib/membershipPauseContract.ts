import {isInboxId} from "./inboxContract";
function obj(v:unknown):Record<string,unknown>{if(!v||typeof v!=="object"||Array.isArray(v))throw new Error("Invalid membership pause");return v as Record<string,unknown>;}
function id(v:unknown){if(!isInboxId(v))throw new Error("Invalid pause identity");return v;}
function date(v:unknown){if(typeof v!=="string"||!Number.isFinite(Date.parse(v)))throw new Error("Invalid pause date");return v;}
function optionalDate(v:unknown){return v===null?null:date(v);}
export function parseMembershipPause(v:unknown){
 const r=obj(v);if(r.plan!=="basic"&&r.plan!=="plus"&&r.plan!=="library")throw new Error("Invalid membership plan");
 if(typeof r.remaining_us!=="string"||!/^\d+$/.test(r.remaining_us)||!Number.isSafeInteger(Number(r.remaining_us))||Number(r.remaining_us)<=0)throw new Error("Invalid remaining duration");
 const cancelledAt=optionalDate(r.cancelled_at);
 const resumedAt=optionalDate(r.resumed_at),effectiveStart=optionalDate(r.effective_start),effectiveEnd=optionalDate(r.effective_end);
 if(cancelledAt!==null&&resumedAt!==null)throw new Error("Conflicting membership terminal events");
 if((resumedAt===null)!==(effectiveStart===null)||(resumedAt===null)!==(effectiveEnd===null))throw new Error("Incomplete resumed period");
 if(effectiveStart&&effectiveEnd&&resumedAt&&(Date.parse(effectiveStart)<Date.parse(resumedAt)||Date.parse(effectiveEnd)<Date.parse(effectiveStart)))throw new Error("Invalid resumed period");
 return {id:id(r.id),caseId:id(r.case_id),entitlementId:id(r.entitlement_id),plan:r.plan,originalStart:date(r.original_start),originalEnd:date(r.original_end),
  pausedAt:date(r.paused_at),remainingUs:Number(r.remaining_us),cancelledAt,resumedAt,effectiveStart,effectiveEnd};
}
export function parseCaseMembershipPauses(v:unknown,caseId:string){
 const r=obj(v);if(r.ok!==true||r.case_id!==caseId||typeof r.economic_closed!=="boolean"||!Array.isArray(r.pauses))throw new Error("Membership pauses unavailable");
 const pauses=r.pauses.map(parseMembershipPause);if(pauses.some(p=>p.caseId!==caseId))throw new Error("Wrong pause case");
 return {economicClosed:r.economic_closed,pauses};
}
export function parseMembershipPauseResult(v:unknown,kind:"pause_recorded"|"resume_recorded",caseId:string,targetId:string){
 const r=obj(v);if(r.ok!==true||r.code!==kind)throw new Error("Membership change not confirmed");
 const p=parseMembershipPause(r.pause);
 if(p.caseId!==caseId||(kind==="pause_recorded"?p.entitlementId!==targetId:p.id!==targetId||p.resumedAt===null))throw new Error("Wrong membership change");
 return p;
}
