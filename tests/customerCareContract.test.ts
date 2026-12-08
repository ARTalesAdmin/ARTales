import {test} from "node:test";
import assert from "node:assert/strict";
import {careDraft,normalizeCareLocale,parseCareEvent,parseCareObservedAt,parseCareQueue,parseCareTaskForCase} from "../lib/customerCareContract";
test("account localization chooses Czech only for stored cs, default English",()=>{
  assert.equal(normalizeCareLocale("cs"),"cs");
  assert.equal(normalizeCareLocale(null),"en");
  assert.match(careDraft("cs").subject,/dotaz k platbě/);
  assert.match(careDraft("en").subject,/payment question/);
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

test("queue uses exact counters and database overdue flags, not render-time clock",()=>{
  const id="c4210000-0000-4000-8000-000000000001";
  const sample={ok:true,open_count:"1101",closed_count:"2",overdue_count:"1",waiting_count:"1",missing_notice_count:"2",unavailable_contact_count:"1",missing_task_count:"0",
    tasks:[{id,case_id:id,state:"delivery_attested",reason:"payment_failure",review_due_at:"2026-12-01T10:00:00Z",created_at:"2026-11-01T10:00:00Z",revision:3,overdue:true,notice_exists:true,contact_available:true,customer_choice:null}]};
  const q=parseCareQueue(sample);
  assert.equal(q.open,1101);
  assert.equal(q.tasks[0].overdue,true);
  assert.throws(()=>parseCareQueue({...sample,tasks:[{...sample.tasks[0],overdue:true,review_due_at:null}]}));
  assert.throws(()=>parseCareQueue({...sample,missing_notice_count:"1102"}));
  assert.equal(parseCareTaskForCase({ok:true,task_id:id}),id);
  assert.equal(parseCareTaskForCase({ok:true,task_id:null}),null);
  assert.throws(()=>parseCareTaskForCase({ok:false,task_id:id}));
});
