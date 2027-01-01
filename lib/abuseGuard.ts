// A4 warm-runtime admission only. Not a distributed firewall or authorization.
import { createHmac, randomBytes } from "node:crypto";
import { isIP } from "node:net";

export const JSON_LIMITS={analytics:8*1024,notes:32*1024,authFormHint:64*1024} as const;
const minute=60_000;
// Intentionally generous for shared NATs, reader image bursts and legitimate sync.
// Fixed named buckets: request paths, submitted e-mails, tokens and IDs never become arbitrary buckets.
export const admissionRules={
  analytics:{source:120,total:1200,windowMs:minute},
  notesRead:{source:180,total:1800,windowMs:minute},
  notesWrite:{source:180,total:1800,windowMs:minute},
  privateMedia:{source:600,total:6000,windowMs:minute},
  paymentQr:{source:60,total:600,windowMs:minute},
  paymentDocument:{source:60,total:600,windowMs:minute},
  inviteLookup:{source:60,total:600,windowMs:minute},
  authEntry:{source:60,total:600,windowMs:minute},
  login:{source:30,total:300,windowMs:minute},
  registration:{source:12,total:120,windowMs:minute},
  recoveryMail:{source:8,total:120,windowMs:minute},
  resetPassword:{source:20,total:240,windowMs:minute},
  inviteRegistration:{source:12,total:120,windowMs:minute},
  notesAccount:{source:180,total:1800,windowMs:minute},
} as const;
export type AdmissionRule=keyof typeof admissionRules;
export type AdmissionResult={allowed:true}|{allowed:false;retryAfter:number};
type WindowState={start:number;used:number;sources:Map<string,number>};
export class LocalAdmission {
  private readonly windows=new Map<AdmissionRule,WindowState>();
  private readonly now:()=>number;
  constructor(now:()=>number=()=>performance.now()){this.now=now;}
  take(rule:AdmissionRule,source:string|null):AdmissionResult{
    const budget=admissionRules[rule],now=this.now();
    let state=this.windows.get(rule);
    if(!state||now<state.start||now-state.start>=budget.windowMs){
      state={start:now,used:0,sources:new Map()};this.windows.set(rule,state);
    }
    const denied=():AdmissionResult=>({allowed:false,retryAfter:Math.max(1,Math.ceil((state.start+budget.windowMs-now)/1000))});
    const used=source===null?0:state.sources.get(source)??0;
    if(state.used>=budget.total||(source!==null&&used>=budget.source))return denied();
    // Synchronous before upstream awaits; at most total distinct keys per live window.
    state.used++;
    if(source!==null)state.sources.set(source,used+1);
    return {allowed:true};
  }
}
const secret=randomBytes(32);
function digest(kind:string,value:string){
  return createHmac("sha256",secret).update(kind+"\0"+value).digest("hex");
}
// Vercel overwrites this platform header on its ingress. Do not trust generic
// forwarding headers or caller-supplied values on other hosts/development.
export function admissionSource(headers:Headers,platform=process.env.VERCEL==="1"):string|null{
  if(!platform)return null;
  const raw=headers.get("x-vercel-forwarded-for");
  if(!raw||raw.length>45||raw.includes("%")||!isIP(raw))return null;
  let normalized=raw;
  if(isIP(raw)===6){
    try {
      normalized=new URL("http://["+raw+"]/").hostname;
      const mapped=/^\[::ffff:([a-f0-9]{1,4}):([a-f0-9]{1,4})\]$/.exec(normalized);
      if(mapped){const hi=parseInt(mapped[1],16),lo=parseInt(mapped[2],16);normalized=[hi>>8,hi&255,lo>>8,lo&255].join(".");}
    } catch {return null;}
  }
  return digest("ip",normalized);
}
export function admissionAccount(id:string){return digest("account",id);}
const runtimeAdmission=new LocalAdmission();
export function takeRequestAdmission(rule:AdmissionRule,headers:Headers){
  return runtimeAdmission.take(rule,admissionSource(headers));
}
export function takeAccountAdmission(rule:AdmissionRule,accountId:string){
  return runtimeAdmission.take(rule,admissionAccount(accountId));
}

export type Rejection={status:400|408|413|415|429;code:string;retryAfter?:number};
export function admissionRejection(result:AdmissionResult):Rejection|null{
  return result.allowed?null:{status:429,code:"rate_limited",retryAfter:result.retryAfter};
}
export function abuseResponse(rejection:Rejection){
  return Response.json({error:rejection.code},{status:rejection.status,headers:{
    "Cache-Control":"private, no-store","X-Content-Type-Options":"nosniff",
    ...(rejection.retryAfter?{"Retry-After":String(rejection.retryAfter)}:{})
  }});
}
export function declaredLengthGuard(headers:Headers,maxBytes:number):Rejection|null{
  const length=headers.get("content-length");
  if(length===null)return null;
  if(!/^\d+$/.test(length))return {status:400,code:"invalid_content_length"};
  const n=Number(length);
  if(!Number.isSafeInteger(n)||n>maxBytes)return {status:413,code:"body_too_large"};
  return null;
}
export function jsonHeaderGuard(headers:Headers,maxBytes:number):Rejection|null{
  const contentType=headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  if(contentType!=="application/json")return {status:415,code:"json_required"};
  const encoding=headers.get("content-encoding")?.trim().toLowerCase();
  if(encoding&&encoding!=="identity")return {status:415,code:"unsupported_content_encoding"};
  return declaredLengthGuard(headers,maxBytes);
}
export type EntryPolicy={rule:AdmissionRule;jsonLimit?:number;formHint?:number};
// Exact routes and fixed method names only, never generic catalogue or editorial limits.
export function entryPolicy(path:string,method:string):EntryPolicy|null {
  const clean=path.replace(/\/$/,"");
  const read=method==="GET"||method==="HEAD";
  if(clean==="/api/analytics/page-view"&&method==="POST")return {rule:"analytics",jsonLimit:JSON_LIMITS.analytics};
  if(clean==="/api/reader/notes"){
    if(read)return {rule:"notesRead"};
    if(method==="POST")return {rule:"notesWrite",jsonLimit:JSON_LIMITS.notes};
    if(method==="DELETE")return {rule:"notesWrite"};
  }
  if(read&&clean==="/api/media/image")return {rule:"privateMedia"};
  if(read&&/^\/api\/payments\/qr\/[^/]+$/.test(clean))return {rule:"paymentQr"};
  if(read&&/^\/api\/payments\/documents\/[^/]+\/[^/]+$/.test(clean))return {rule:"paymentDocument"};
  const invite=/^\/invite\/[^/]+$/.test(clean);
  if(read&&invite)return {rule:"inviteLookup"};
  if(method==="POST"&&(invite||["/login","/register","/forgot-password","/reset-password"].includes(clean)))return {rule:"authEntry",formHint:JSON_LIMITS.authFormHint};
  return null;
}
export function entryHeaderRejection(policy:EntryPolicy,headers:Headers){
  return policy.jsonLimit?jsonHeaderGuard(headers,policy.jsonLimit):
    policy.formHint?declaredLengthGuard(headers,policy.formHint):null;
}
