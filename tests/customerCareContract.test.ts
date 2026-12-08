import {test} from "node:test";
import assert from "node:assert/strict";
import {careDraft,normalizeCareLocale,parseCareEvent,parseCareObservedAt,parseCareQueue} from "../lib/customerCareContract";
test("account localization chooses Czech only for stored cs, default English",()=>{
  assert.equal(normalizeCareLocale("cs"),"cs");
  assert.equal(normalizeCareLocale(null),"en");
  assert.match(careDraft("cs").subject,/posouzení/);
  assert.match(careDraft("en").subject,/payment review/);
  for(const lang of ["cs","en"] as const)assert.match(careDraft(lang).body,/https:\/\/artales\.net\/account\/inbox/);
});
test("manual event input uses explicit UTC, rejects invalid date",()=>{
  assert.equal(parseCareObservedAt("2026-12-08T12:30"),"2026-12-08T12:30:00.000Z");
  assert.equal(parseCareObservedAt("2026-02-31T12:30"),null);
  assert.equal(parseCareObservedAt("2026-12-08T12:30+01:00"),null);
  const id="c4200000-0000-4000-8000-000000000001";
  assert.equal(parseCareEvent({ok:true,event_id:id,kind:"prepared",revision:1},id,"prepared",0).revision,1);
  assert.throws(()=>parseCareEvent({ok:true,event_id:id,kind:"prepared",revision:2},id,"prepared",0));
  assert.throws(()=>parseCareQueue({ok:true,open_count:"0",overdue_count:"1",waiting_count:"0",tasks:[]}));
});
