import { isInboxId } from "./inboxContract";

export type WithdrawalRight = {
  entitlement_id: string; funding_debit: string; funding_ledger: "at" | "member";
  entitlement_type: "online_read" | "membership_access"; title: string | null;
  is_active: boolean; fully_attributable: boolean; allowance_remaining: number | null;
  starts_at: string; expires_at: string | null;
};
export type WithdrawalDecision = {id:string; kind:"release"|"reverse"|"revoke"; note:string; actor_id:string; recorded_at:string; entitlement_id:string|null; funding_debit_id:string|null; at_quantity:number; member_quantity:number};
export type WithdrawalEconomics =
  | {code:"review_only"; order_id:string|null}
  | {code:"other_case"; case_id:string}
  | {code:"registered"; order_id:string; emission_id:string; issued:number; reserved_at:number; held:number; consumed_at_registration:number; available:number; resolution:null|"release"|"reverse"; rights:WithdrawalRight[]; decisions:WithdrawalDecision[]};

const obj=(x:unknown): x is Record<string,unknown>=>!!x&&typeof x==="object"&&!Array.isArray(x);
const qty=(x:unknown): x is number=>typeof x==="number"&&Number.isSafeInteger(x)&&x>=0;
const date=(x:unknown): x is string=>typeof x==="string"&&Number.isFinite(Date.parse(x));
export function parseWithdrawalEconomics(x:unknown):WithdrawalEconomics|null {
  if(!obj(x))return null;
  if(x.code==="review_only"&&(x.order_id===null||isInboxId(x.order_id)))return {code:x.code,order_id:x.order_id};
  if(x.code==="other_case"&&isInboxId(x.case_id))return {code:x.code,case_id:x.case_id};
  if(x.code!=="registered"||!isInboxId(x.order_id)||!isInboxId(x.emission_id)||!qty(x.issued)||!qty(x.reserved_at)||!qty(x.held)||!qty(x.consumed_at_registration)||!qty(x.available)||
    x.issued!==x.reserved_at+x.consumed_at_registration||x.held!==(x.resolution===null?x.reserved_at:0)||![null,"release","reverse"].includes(x.resolution as null|string)||!Array.isArray(x.rights)||!Array.isArray(x.decisions))return null;
  if(x.rights.some(r=>!obj(r)||!isInboxId(r.entitlement_id)||!isInboxId(r.funding_debit)||(r.funding_ledger!=="at"&&r.funding_ledger!=="member")||(r.entitlement_type!=="online_read"&&r.entitlement_type!=="membership_access")||(r.title!==null&&typeof r.title!=="string")||typeof r.is_active!=="boolean"||typeof r.fully_attributable!=="boolean"||(r.allowance_remaining!==null&&!qty(r.allowance_remaining))||!date(r.starts_at)||(r.expires_at!==null&&(!date(r.expires_at)||Date.parse(r.expires_at)<Date.parse(r.starts_at)))))return null;
  if(x.decisions.some(d=>!obj(d)||!isInboxId(d.id)||!isInboxId(d.actor_id)||(d.kind!=="release"&&d.kind!=="reverse"&&d.kind!=="revoke")||typeof d.note!=="string"||!date(d.recorded_at)||!qty(d.at_quantity)||!qty(d.member_quantity)||(d.kind==="revoke"?(!isInboxId(d.entitlement_id)||!isInboxId(d.funding_debit_id)):(d.entitlement_id!==null||d.funding_debit_id!==null))))return null;
  return x as unknown as WithdrawalEconomics;
}
