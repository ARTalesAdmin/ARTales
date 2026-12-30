// D4: pure observed-tab analytics. No user/account identity stitching or raw event exports.
export const REPORT_TZ = "Europe/Prague";
export const TELEMETRY_FROM_DAY = "2026-12-27"; // conservative after documented #413 production checkpoint
export const REPORT_ROW_LIMIT = 50000;
const dayMs=86_400_000;
const dayPattern=/^\d{4}-\d{2}-\d{2}$/;
const uuidPattern=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const validWorkSlug=(v:unknown):v is string=>typeof v==="string"&&/^[a-z0-9_-]{1,240}$/i.test(v);
const dateFormatter=new Intl.DateTimeFormat("en-CA",{timeZone:REPORT_TZ,year:"numeric",month:"2-digit",day:"2-digit"});
export function pragueDay(date:Date){
  const parts=dateFormatter.formatToParts(date);
  return ["year","month","day"].map(type=>parts.find(p=>p.type===type)?.value).join("-");
}
function validDay(v:unknown):v is string{
  if(typeof v!=="string"||!dayPattern.test(v)||v<"2000-01-01"||v>"2100-12-31")return false;
  const n=Date.parse(v+"T00:00:00Z");
  return Number.isFinite(n)&&new Date(n).toISOString().slice(0,10)===v;
}
export function shiftDay(day:string,delta:number){
  return new Date(Date.parse(day+"T00:00:00Z")+delta*dayMs).toISOString().slice(0,10);
}
// Prague offset at local midnight; DST changes occur later in the day.
export function pragueMidnight(day:string){
  const guess=new Date(day+"T00:00:00Z");
  const parts=new Intl.DateTimeFormat("en-US",{timeZone:REPORT_TZ,year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",second:"2-digit",hourCycle:"h23"}).formatToParts(guess);
  const v=(type:string)=>Number(parts.find(p=>p.type===type)?.value);
  const localAsUtc=Date.UTC(v("year"),v("month")-1,v("day"),v("hour"),v("minute"),v("second"));
  return new Date(guess.getTime()*2-localAsUtc).toISOString();
}
export type MarketingPeriod={from:string;to:string;start:string;cutoff:string;telemetryStart:string|null;days:string[]};
export function parseMarketingPeriod(from:unknown,to:unknown,now=new Date()):MarketingPeriod|null{
  const today=pragueDay(now);
  if(from===undefined&&to===undefined){from=shiftDay(today,-29);to=today;}
  if(!validDay(from)||!validDay(to)||from>to||to>today)return null;
  const count=(Date.parse(to)-Date.parse(from))/dayMs+1;
  if(count>90)return null;
  const start=pragueMidnight(from), cutoff=pragueMidnight(shiftDay(to,1));
  const until=new Date(Math.min(Date.parse(cutoff),now.getTime())).toISOString();
  const telemetryDay=from<TELEMETRY_FROM_DAY?TELEMETRY_FROM_DAY:from;
  return {from,to,start,cutoff:until,telemetryStart:telemetryDay>to?null:pragueMidnight(telemetryDay),days:Array.from({length:count},(_,i)=>shiftDay(from,i))};
}
export function periodQuery(p:MarketingPeriod){return new URLSearchParams({from:p.from,to:p.to}).toString()}
export const sourceCodes=["google","seznam","bing","duckduckgo","yahoo","other_search","facebook","instagram","pinterest","reddit","linkedin","x","youtube","other_social","chatgpt","perplexity","claude","gemini","copilot","other_external","internal","direct_unknown"] as const;
export type SourceCode=typeof sourceCodes[number];
const domains:ReadonlyArray<readonly [SourceCode,readonly string[]]>=[
  ["google",["google.com","google.cz","google.co.uk","google.de","google.fr","google.sk","google.pl","google.at","google.ca","google.com.au","google.it","google.es"]],
  ["seznam",["seznam.cz"]],["bing",["bing.com"]],["duckduckgo",["duckduckgo.com"]],["yahoo",["yahoo.com","yahoo.co.jp"]],
  ["other_search",["ecosia.org","brave.com","qwant.com","startpage.com","yandex.com","yandex.ru"]],
  ["facebook",["facebook.com","fb.com"]],["instagram",["instagram.com"]],["pinterest",["pinterest.com","pinterest.cz","pin.it"]],
  ["reddit",["reddit.com","redd.it"]],["linkedin",["linkedin.com"]],["x",["x.com","twitter.com","t.co"]],["youtube",["youtube.com","youtu.be"]],
  ["other_social",["tiktok.com","threads.net","bsky.app","mastodon.social"]],
  ["chatgpt",["chatgpt.com","chat.openai.com"]],["perplexity",["perplexity.ai"]],["claude",["claude.ai"]],["gemini",["gemini.google.com"]],["copilot",["copilot.microsoft.com"]],
];
export function classifySource(referrer:string|null):SourceCode{
  if(!referrer)return "direct_unknown";
  try{
    const url=new URL(referrer);
    if(!["https:","http:"].includes(url.protocol)||url.username||url.password)return "direct_unknown";
    const host=url.hostname.toLowerCase().replace(/\.$/,"");
    if(host==="artales.net"||host==="www.artales.net")return "internal";
    // Specific AI domains before broad search-provider domains, e.g. gemini.google.com.
    for(const [code,hosts] of [...domains.slice(-5),...domains.slice(0,-5)]){
      if(hosts.some(h=>host===h||host.endsWith("."+h)))return code;
    }
    return "other_external";
  }catch{return "direct_unknown";}
}
export type PageEvent={id:string;session_id:string|null;created_at:string;referrer:string|null;environment:string|null;event_type:string|null;entity_type:string|null;entity_slug:string|null};
export type WorkInfo={slug:string;title:string;title_cs:string|null;title_en:string|null};
export type BusinessRows={profiles:{id:string;created_at:string}[];intents:{id:string;created_at:string}[];orders:ConfirmedCandidate[]};
export type ConfirmedCandidate={id:string;fulfilled_at:string;provider:string;currency:string;total_amount_cents:number;proof_order:unknown;proof_provider:unknown;proof_currency:unknown;proof_amount:unknown;proof_method:unknown;fulfillment_order:unknown;fulfillment_ok:unknown};
// Exact C1 QR attestation predicates, not order status and not bank cash.
export function isRecordedConfirmation(row:ConfirmedCandidate){
  return row.provider==="manual_qr"&&["CZK","EUR"].includes(row.currency)&&Number.isSafeInteger(row.total_amount_cents)&&row.total_amount_cents>0&&
    row.proof_order===row.id&&row.proof_provider===row.provider&&row.proof_currency===row.currency&&row.proof_amount===row.total_amount_cents&&row.proof_method==="admin_attestation"&&
    row.fulfillment_order===row.id&&row.fulfillment_ok===true;
}
type StageCounts={tabs:number;detailTabs:number;readerTabs:number;progressedTabs:number;registerPageTabs:number;checkoutTabs:number};
type Daily={day:string;telemetry:boolean;tabs:number;events:number;detailTabs:number;readerTabs:number;profiles:number;intents:number;confirmations:number};
type SourceRow=StageCounts&{source:SourceCode};
type WorkRow=WorkInfo&{tabs:number;detailTabs:number;readerTabs:number;progressedTabs:number};
export type MarketingReport={period:MarketingPeriod;generatedAt:string;total:StageCounts;daily:Daily[];sources:SourceRow[];works:WorkRow[];business:{profiles:number;intents:number;confirmations:number};quality:{unkeyedPublicEvents:number;internalTabsExcluded:number;unclassifiedConfirmationCandidates:number;unknownWorkEvents:number}};
const stages=():StageCounts=>({tabs:0,detailTabs:0,readerTabs:0,progressedTabs:0,registerPageTabs:0,checkoutTabs:0});
function addStages(target:StageCounts,value:StageCounts){for(const k of Object.keys(value) as (keyof StageCounts)[])target[k]+=value[k]}
const isPublic=(e:PageEvent)=>e.environment==="public"||e.environment==="reader";
function eventTime(e:{created_at:string}){return Date.parse(e.created_at)}
function inRange(timestamp:string,start:string,cutoff:string){
  const ms=Date.parse(timestamp);
  if(!Number.isFinite(ms))throw new Error("invalid_report_timestamp");
  return ms>=Date.parse(start)&&ms<Date.parse(cutoff);
}
function ratioPercent(n:number,d:number){return d===0?null:Math.round(n/d*1000)/10}
export const continuationPercent=(r:{progressedTabs:number;detailTabs:number})=>ratioPercent(r.progressedTabs,r.detailTabs);

export function buildMarketingReport(period:MarketingPeriod,events:PageEvent[],works:WorkInfo[],businessRows:BusinessRows,generatedAt=period.cutoff):MarketingReport{
  const daily=period.days.map(day=>({day,telemetry:day>=TELEMETRY_FROM_DAY,tabs:0,events:0,detailTabs:0,readerTabs:0,profiles:0,intents:0,confirmations:0}));
  const days=new Map(daily.map(d=>[d.day,d]));
  const known=new Map(works.filter(w=>validWorkSlug(w.slug)).map(w=>[w.slug,w]));
  const workRows=new Map<string,WorkRow>();
  const sources=new Map<SourceCode,SourceRow>();
  const total=stages();
  const quality={unkeyedPublicEvents:0,internalTabsExcluded:0,unclassifiedConfirmationCandidates:0,unknownWorkEvents:0};
  const byTab=new Map<string,PageEvent[]>();
  if(period.telemetryStart)for(const e of events){
    if(!inRange(e.created_at,period.telemetryStart,period.cutoff))continue;
    if(!e.session_id||!uuidPattern.test(e.session_id)){if(isPublic(e))quality.unkeyedPublicEvents++;continue;}
    const key=e.session_id.toLowerCase();
    const arr=byTab.get(key)??[];arr.push(e);byTab.set(key,arr);
  }
  for(const tabEvents of byTab.values()){
    const publicEvents=tabEvents.filter(isPublic);
    if(!publicEvents.length)continue;
    if(tabEvents.some(e=>e.environment==="admin"||e.environment==="member")){quality.internalTabsExcluded++;continue;}
    publicEvents.sort((a,b)=>eventTime(a)-eventTime(b)||a.id.localeCompare(b.id));
    const first=publicEvents[0]; const firstTime=eventTime(first);
    const firstSources=new Set(publicEvents.filter(e=>eventTime(e)===firstTime).map(e=>classifySource(e.referrer)));
    const source=firstSources.size===1?classifySource(first.referrer):"direct_unknown";
    const touchedDays=new Map<string,{detail:boolean;reader:boolean}>();
    const tabWorks=new Map<string,{detail:boolean;reader:boolean;progressed:boolean;firstDetail:number}>();
    for(const e of publicEvents){
      const day=pragueDay(new Date(e.created_at)), d=days.get(day);
      if(!d)throw new Error("invalid_report_day");
      d.events++;
      const dayState=touchedDays.get(day)??{detail:false,reader:false};touchedDays.set(day,dayState);
      const detail=e.environment==="public"&&e.event_type==="work_detail_view"&&e.entity_type==="work";
      const reader=e.environment==="reader"&&e.event_type==="reader_open"&&e.entity_type==="work";
      if(!detail&&!reader)continue;
      if(!e.entity_slug||!known.has(e.entity_slug)){quality.unknownWorkEvents++;continue;}
      const state=tabWorks.get(e.entity_slug)??{detail:false,reader:false,progressed:false,firstDetail:Infinity};
      if(detail){state.detail=true;state.firstDetail=Math.min(state.firstDetail,eventTime(e));dayState.detail=true;}
      if(reader){state.reader=true;dayState.reader=true;if(eventTime(e)>state.firstDetail)state.progressed=true;}
      tabWorks.set(e.entity_slug,state);
    }
    for(const [day,state] of touchedDays){const d=days.get(day)!;d.tabs++;d.detailTabs+=Number(state.detail);d.readerTabs+=Number(state.reader);}
    const seen=[...tabWorks.values()];
    const value:StageCounts={tabs:1,detailTabs:Number(seen.some(s=>s.detail)),readerTabs:Number(seen.some(s=>s.reader)),progressedTabs:Number(seen.some(s=>s.progressed)),
      registerPageTabs:Number(tabEvents.some(e=>eventTime(e)>firstTime&&e.environment==="auth"&&e.event_type==="auth_page_view"&&e.entity_slug==="register")),
      checkoutTabs:Number(tabEvents.some(e=>eventTime(e)>firstTime&&e.environment==="checkout"&&e.event_type==="checkout_page_view"))};
    addStages(total,value);
    const sourceRow=sources.get(source)??{source,...stages()}; addStages(sourceRow,value);sources.set(source,sourceRow);
    for(const [slug,state] of tabWorks){
      const w=workRows.get(slug)??{...known.get(slug)!,tabs:0,detailTabs:0,readerTabs:0,progressedTabs:0};
      w.tabs++;w.detailTabs+=Number(state.detail);w.readerTabs+=Number(state.reader);w.progressedTabs+=Number(state.progressed);workRows.set(slug,w);
    }
  }
  const business={profiles:0,intents:0,confirmations:0};
  for(const key of ["profiles","intents"] as const)for(const row of businessRows[key]){
    if(!inRange(row.created_at,period.start,period.cutoff))continue;
    business[key]++;days.get(pragueDay(new Date(row.created_at)))![key]++;
  }
  for(const row of businessRows.orders){
    if(!inRange(row.fulfilled_at,period.start,period.cutoff))continue;
    if(!isRecordedConfirmation(row)){quality.unclassifiedConfirmationCandidates++;continue;}
    business.confirmations++;days.get(pragueDay(new Date(row.fulfilled_at)))!.confirmations++;
  }
  return {period,generatedAt,total,daily,sources:[...sources.values()].sort((a,b)=>b.tabs-a.tabs||a.source.localeCompare(b.source)),works:[...workRows.values()].sort((a,b)=>b.tabs-a.tabs||b.progressedTabs-a.progressedTabs||a.slug.localeCompare(b.slug)),business,quality};
}

export class ReportReadError extends Error{readonly code:"too_large"|"unavailable";constructor(code:"too_large"|"unavailable"){super(code);this.code=code;}}
type PageFetch=(offset:number,limit:number,first:boolean)=>PromiseLike<{data:unknown[]|null;error:unknown;count?:number|null}>;
/** Explicit count + bounded stable pagination; never present a silently truncated report. */
export async function collectReportRows<T extends {id:string}>(fetchPage:PageFetch,max=REPORT_ROW_LIMIT,pageSize=500):Promise<T[]>{
  const rows:T[]=[];const ids=new Set<string>();let expected:number|null=null;
  for(;;){
    const first=expected===null;const result=await fetchPage(rows.length,pageSize,first);
    if(result.error||!Array.isArray(result.data))throw new ReportReadError("unavailable");
    if(first){
      const n=result.count;
      if(typeof n!=="number"||!Number.isSafeInteger(n)||n<0)throw new ReportReadError("unavailable");
      if(n>max)throw new ReportReadError("too_large");expected=n;
    }
    if(!result.data.length&&rows.length!==expected)throw new ReportReadError("unavailable");
    for(const raw of result.data){
      if(!raw||typeof raw!=="object"||!("id" in raw)||typeof raw.id!=="string"||ids.has(raw.id))throw new ReportReadError("unavailable");
      ids.add(raw.id);rows.push(raw as T);
    }
    if(rows.length===expected)return rows;
    if(rows.length>expected!||rows.length>max)throw new ReportReadError("unavailable");
  }
}
function csvCell(value:string|number|null){
  let s=value===null?"":String(value);
  if(typeof value==="string"&&/^[\s\u0000-\u001f\u007f]*[=+\-@]/.test(s))s="'"+s;
  return '"'+s.replace(/"/g,'""')+'"';
}
export function marketingReportCsv(r:MarketingReport){
  const rows:(string|number|null)[][]=[["section","key","label","metric","value"]];
  const add=(section:string,key:string,label:string,metric:string,value:string|number|null)=>rows.push([section,key,label,metric,value]);
  for(const [k,v] of Object.entries({from:r.period.from,to:r.period.to,start:r.period.start,cutoff_exclusive:r.period.cutoff,timezone:REPORT_TZ,telemetry_start:r.period.telemetryStart,generated_at:r.generatedAt,source_basis:"first_observed_public_event_in_period_not_acquisition",conversion_basis:"same_tab_same_published_work_strictly_later_reader",business_basis:"independent_counts_not_attributed",consent_basis:"post_checkpoint_no_row_level_consent_proof"}))add("report","","",k,v);
  for(const [k,v] of Object.entries(r.total))add("observed_tabs","","",k,r.period.telemetryStart?v:null);
  add("observed_tabs","","","continuation_pct",r.period.telemetryStart?continuationPercent(r.total):null);
  for(const [k,v] of Object.entries(r.business))add("business","","",k,v);
  for(const [k,v] of Object.entries(r.quality))add("quality","","",k,k==="unclassifiedConfirmationCandidates"||r.period.telemetryStart?v:null);
  for(const d of r.daily){
    for(const k of ["tabs","events","detailTabs","readerTabs"] as const)add("day",d.day,"",k,d.telemetry?d[k]:null);
    for(const k of ["profiles","intents","confirmations"] as const)add("day",d.day,"",k,d[k]);
  }
  for(const s of r.sources){for(const [k,v] of Object.entries(s))if(k!=="source")add("source",s.source,"",k,v);add("source",s.source,"","continuation_pct",continuationPercent(s));}
  for(const w of r.works){for(const k of ["tabs","detailTabs","readerTabs","progressedTabs"] as const)add("work",w.slug,w.title,k,w[k]);add("work",w.slug,w.title,"continuation_pct",continuationPercent(w));}
  return "\uFEFF"+rows.map(row=>row.map(csvCell).join(";")).join("\r\n")+"\r\n";
}
