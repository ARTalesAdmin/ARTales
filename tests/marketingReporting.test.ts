import assert from "node:assert/strict";
import test from "node:test";
import { buildMarketingReport, classifySource, collectReportRows, continuationPercent, isRecordedConfirmation, marketingReportCsv, parseMarketingPeriod, pragueDay, pragueMidnight, ReportReadError, type PageEvent, type ConfirmedCandidate, type WorkInfo } from "../lib/marketingReporting";

const now=new Date("2026-12-30T12:00:00Z");
const period=parseMarketingPeriod("2026-12-25","2026-12-30",now)!;
const tab=(n:number)=>"00000000-0000-4000-8000-"+String(n).padStart(12,"0");
let seq=0;
function event(n:number|null,date:string,environment:string,event_type:string,entity_slug:string|null=null,referrer:string|null=null):PageEvent{
  return {id:"event-private-"+(++seq),session_id:n===null?null:tab(n),created_at:date,environment,event_type,entity_slug,entity_type:entity_slug&&["work_detail_view","reader_open"].includes(event_type)?"work":null,referrer};
}
const at=(hour:number,day=28)=>"2026-12-"+day+"T"+String(hour).padStart(2,"0")+":00:00Z";
const detail=(n:number,h:number,slug="alpha",day=28,source:string|null="https://www.google.cz/private?query=hidden")=>event(n,at(h,day),"public","work_detail_view",slug,source);
const reader=(n:number,h:number,slug="alpha",day=28)=>event(n,at(h,day),"reader","reader_open",slug);
const works:WorkInfo[]=[{slug:"alpha",title:'=SUM(1,2) "Alpha"',title_cs:"Alfa",title_en:"Alpha"},{slug:"beta",title:"Beta",title_cs:null,title_en:null}];
function confirmed(id:string, time=at(10)):ConfirmedCandidate{
  return {id,fulfilled_at:time,provider:"manual_qr",currency:"CZK",total_amount_cents:1000,proof_order:id,proof_provider:"manual_qr",proof_currency:"CZK",proof_amount:1000,proof_method:"admin_attestation",fulfillment_order:id,fulfillment_ok:true};
}
const empty={profiles:[],intents:[],orders:[]};
test("Prague inclusive dates, DST, bounded ranges, future and malformed input",()=>{
  assert.equal(pragueDay(new Date("2026-12-28T23:30:00Z")),"2026-12-29");
  assert.equal(pragueMidnight("2027-03-28"),"2027-03-27T23:00:00.000Z");
  assert.equal(pragueMidnight("2027-03-29"),"2027-03-28T22:00:00.000Z");
  assert.equal(pragueMidnight("2027-10-31"),"2027-10-30T22:00:00.000Z");
  assert.equal(pragueMidnight("2027-11-01"),"2027-10-31T23:00:00.000Z");
  const defaultPeriod=parseMarketingPeriod(undefined,undefined,now)!;
  assert.equal(defaultPeriod.days.length,30);
  assert.equal(defaultPeriod.cutoff,now.toISOString());
  assert.equal(period.telemetryStart,"2026-12-26T23:00:00.000Z");
  assert.equal(parseMarketingPeriod("2026-12-25","2026-12-26",now)?.telemetryStart,null);
  for(const [a,b] of [["2026-02-30","2026-12-30"],["2026-01-01","2026-12-30"],["2026-12-31","2026-12-31"],["2026-12-28","2026-12-27"],[["2026-12-25"],"2026-12-29"],[undefined,"2026-12-30"]]) assert.equal(parseMarketingPeriod(a,b,now),null);
});
test("source classification uses hostname boundaries, AI hosts before Google, masks arbitrary referrers",()=>{
  for(const [url,source] of [[null,"direct_unknown"],["https://www.google.cz/search?q=hidden","google"],["https://gemini.google.com/","gemini"],["https://chatgpt.com/","chatgpt"],["https://www.seznam.cz/","seznam"],["https://l.instagram.com/","instagram"],["https://www.artales.net/","internal"],["https://google.cz.evil.example/","other_external"],["https://evilgoogle.com/","other_external"],["https://google.com@evil.example/","direct_unknown"],["javascript:alert(1)","direct_unknown"]]) assert.equal(classifySource(url),source);
});
test("ordered same-tab, same-work detail to reader; no across-tab, before, tie or wrong-work attribution",()=>{
  const events=[
    detail(1,8),detail(1,9),reader(1,10),reader(1,11),
    event(1,at(12),"auth","auth_page_view","register"),event(1,at(14),"checkout","checkout_page_view"),
    detail(2,8,"alpha"),reader(2,9,"beta"),
    reader(3,8),detail(3,9),detail(4,8),reader(5,9),detail(6,8),reader(6,8),
    detail(7,8),reader(7,10),event(7,at(11),"admin","admin_page_view"),
    detail(8,8,"unpublished"),reader(8,9,"unpublished"),
    detail(9,8,"alpha",26),reader(9,9,"alpha",27), // no pre-cutoff detail
    event(null,at(8),"public","work_detail_view","alpha"),detail(10,8,"alpha",28,"https://chatgpt.com/"),reader(10,1,"alpha",29),
    detail(11,14,"alpha",30) // future relative to cutoff
  ];
  const r=buildMarketingReport(period,events.reverse(),works,empty);
  assert.deepEqual(r.total,{tabs:9,detailTabs:6,readerTabs:7,progressedTabs:2,registerPageTabs:1,checkoutTabs:1});
  assert.equal(continuationPercent(r.total),33.3);
  assert.equal(r.quality.unkeyedPublicEvents,1);assert.equal(r.quality.internalTabsExcluded,1);assert.equal(r.quality.unknownWorkEvents,2);
  assert.equal(r.works.find(w=>w.slug==="alpha")?.progressedTabs,2);
  assert.equal(r.works.find(w=>w.slug==="beta")?.progressedTabs,0);
  assert.equal(r.sources.find(s=>s.source==="chatgpt")?.progressedTabs,1);
  assert.equal(r.daily.find(d=>d.day==="2026-12-25")?.telemetry,false);
  assert.equal(r.daily.find(d=>d.day==="2026-12-29")?.readerTabs,1);
  assert.equal(r.daily.reduce((sum,d)=>sum+d.tabs,0),10);
});
test("ambiguous timestamp source is unknown; checkout/auth-only tabs aren't acquired",()=>{
  const r=buildMarketingReport(period,[detail(1,8),detail(1,8,"alpha",28,"https://chatgpt.com"),event(2,at(8),"checkout","checkout_page_view"),event(3,at(8),"auth","auth_page_view","register"),event(1,at(7),"checkout","checkout_page_view")],works,empty);
  assert.equal(r.total.tabs,1);assert.equal(r.sources[0].source,"direct_unknown");assert.equal(r.total.checkoutTabs,0);
});
test("strict confirmation evidence and independent business counts including pre-telemetry period",()=>{
  const valid=confirmed("order-private");
  for(const patch of [{proof_order:"different"},{proof_amount:"1000"},{proof_method:"api"},{fulfillment_ok:"true"},{proof_currency:"EUR"},{proof_provider:"other"},{total_amount_cents:0},{fulfillment_order:"different"},{provider:"other"}])assert.equal(isRecordedConfirmation({...valid,...patch}),false);
  assert.equal(isRecordedConfirmation(valid),true);
  const r=buildMarketingReport(period,[detail(1,8)],works,{profiles:[{id:"profile-private",created_at:at(8,25)}],intents:[{id:"intent-private",created_at:at(11)}],orders:[valid,{...confirmed("bad"),proof_method:null}]});
  assert.deepEqual(r.business,{profiles:1,intents:1,confirmations:1});
  assert.equal(r.quality.unclassifiedConfirmationCandidates,1);
  assert.equal(r.daily[0].profiles,1);assert.equal(r.total.registerPageTabs,0);
  const csv=marketingReportCsv(r);
  assert(csv.startsWith("\uFEFF"));assert(csv.includes('"day";"2026-12-25";"";"tabs";""'));
  assert(csv.includes('"day";"2026-12-25";"";"profiles";"1"'));
  assert(csv.includes("'=SUM(1,2) \"\"Alpha\"\""));
  for(const secret of ["profile-private","intent-private","order-private","event-private",tab(1),"https://www.google.cz","query=hidden"])assert(!csv.includes(secret));
  const noTelemetry=buildMarketingReport(parseMarketingPeriod("2026-12-25","2026-12-26",now)!,[detail(1,8)],works,empty);
  assert(marketingReportCsv(noTelemetry).includes('"observed_tabs";"";"";"tabs";""'));
  assert.equal(continuationPercent(noTelemetry.total),null);
});
test("pagination with server cap, exact count, rejects truncation, duplicate IDs, errors and excess",async()=>{
  const data=Array.from({length:11},(_,i)=>({id:String(i)}));
  const result=await collectReportRows<{id:string}>((offset,_limit,first)=>Promise.resolve({data:data.slice(offset,offset+3),error:null,count:first?11:null}),20,5);
  assert.deepEqual(result,data);
  const reject=async(fetcher:Parameters<typeof collectReportRows>[0],code:string)=>assert.rejects(collectReportRows(fetcher,20,5),(e:unknown)=>e instanceof ReportReadError&&e.code===code);
  await reject(()=>Promise.resolve({data:[],error:null,count:21}),"too_large");
  await reject(()=>Promise.resolve({data:[],error:null,count:null}),"unavailable");
  await reject(()=>Promise.resolve({data:[],error:null,count:1}),"unavailable");
  await reject(()=>Promise.resolve({data:[{id:"1"}],error:null,count:2}),"unavailable");
  await reject(()=>Promise.resolve({data:null,error:"failure",count:0}),"unavailable");
});
