import assert from "node:assert/strict";
import { test } from "node:test";
import { createHash, createHmac } from "node:crypto";
import { dispatchMail, kinds, mailEnabled, prepareMail, subjectFor, type MailKind, type MailPort } from "../lib/transactionalMail";
import { receiveMailDeliveryWebhook, verifyMailDeliveryWebhook } from "../lib/transactionalMailWebhook";
const ref="11111111-1111-4111-8111-111111111111", attempt="22222222-2222-4222-8222-222222222222";
const provider="33333333-3333-4333-8333-333333333333";
const key=Buffer.alloc(32,7),secret="whsec_"+key.toString("base64");
const config={VERCEL_ENV:"production",ARTALES_TRANSACTIONAL_EMAIL_ENABLED:"true",RESEND_API_KEY:"re_mock_only",ARTALES_RESEND_WEBHOOK_SECRET:secret};
const content="Originální doklad Č\nSecond line.\n";
const sha256=createHash("sha256").update(content).digest("hex");
function source(kind:MailKind="contract_confirmation",locale:"cs"|"en"="cs"){
  return {claimed:true,reference:ref,kind,locale,recipient:"reader@example.test",content,sha256,subject:subjectFor(kind,locale,ref),attempt_id:attempt,started_at:new Date().toISOString()};
}
test("all six templates attach exact UTF-8 bytes and do not reconstruct content",()=>{
  for(const kind of kinds)for(const locale of ["cs","en"] as const){
    const s=source(kind,locale),p=prepareMail(s,ref,kind);
    assert.ok(p);
    assert.equal(Buffer.from(p.body.attachments[0].content,"base64").toString("utf8"),content);
    assert.equal(p.body.subject,s.subject);
    assert.equal(p.body.reply_to,"info@artales.net");
    assert.equal(p.body.to[0],s.recipient);
    assert.match(p.body.html,/ARTales/);
    assert.equal(p.key,"artales-document/v1/"+kind+"/"+ref);
    assert.equal(prepareMail({...s,content:content+"tampered"},ref,kind),null);
    assert.equal(prepareMail({...s,recipient:"a@example.test,b@example.test"},ref,kind),null);
    assert.equal(prepareMail({...s,subject:"unexpected"},ref,kind),null);
  }
});
test("default, preview and missing webhook key deny before any claim",async()=>{
  for(const c of [{},{...config,VERCEL_ENV:"preview"},{...config,ARTALES_TRANSACTIONAL_EMAIL_ENABLED:"false"},{...config,ARTALES_RESEND_WEBHOOK_SECRET:undefined}]){
    assert.equal(mailEnabled(c),false);
    const never=async()=>{throw Error("unexpected effect");};
    assert.equal(await dispatchMail(ref,kinds[0],c,{claim:never,record:never,request:never}),"disabled");
  }
});
test("only confirmed claim winner sends one request; acceptance is not delivery",async()=>{
  let claimed=false,requests=0,records=0;
  const port:MailPort={
    claim:async()=>{if(claimed)return {claimed:false};claimed=true;return source();},
    request:async(url,init)=>{requests++;assert.equal(url,"https://api.resend.com/emails");assert.equal(new Headers(init.headers).get("Idempotency-Key"),"artales-document/v1/contract_confirmation/"+ref);return Response.json({id:provider});},
    record:async(id,outcome,providerId)=>{records++;assert.equal(id,attempt);assert.equal(outcome,"provider_accepted");assert.equal(providerId,provider);return true;},
  };
  assert.deepEqual((await Promise.all([dispatchMail(ref,kinds[0],config,port),dispatchMail(ref,kinds[0],config,port)])).sort(),["not_claimed","provider_accepted"]);
  assert.equal(requests,1);assert.equal(records,1);
});
test("ambiguous request, HTTP rejection and invalid response do not cause retry",async()=>{
  for(const request of [async()=>{throw Error("timeout");},async()=>new Response(null,{status:429}),async()=>Response.json({id:"invalid"})]){
    let count=0;
    const result=await dispatchMail(ref,kinds[0],config,{claim:async()=>source(),request:async()=>{count++;return request();},
      record:async(_id,outcome,id)=>{assert.equal(outcome,"unknown");assert.equal(id,null);return true;}});
    assert.equal(result,"unknown");assert.equal(count,1);
  }
});
test("stale claim never sends; missing record confirmation does not repeat",async()=>{
  let calls=0;
  assert.equal(await dispatchMail(ref,kinds[0],config,{claim:async()=>({...source(),started_at:"2000-01-01T00:00:00Z"}),
    request:async()=>{calls++;return Response.json({id:provider});},record:async(_,outcome)=>{assert.equal(outcome,"not_sent");return true;}}),"not_sent");
  assert.equal(calls,0);
  assert.equal(await dispatchMail(ref,kinds[0],config,{claim:async()=>source(),request:async()=>{calls++;return Response.json({id:provider});},record:async()=>false}),"result_unconfirmed");
  assert.equal(calls,1);
});
test("signed webhook authenticates raw body, rejects tampering and stale timestamps",async()=>{
  const now=Date.now(),ts=String(Math.floor(now/1000)),id="msg_test_1";
  const raw=Buffer.from(JSON.stringify({type:"email.delivered",created_at:new Date(now).toISOString(),
    data:{email_id:provider,from:"ARTales <notifications@artales.net>",to:["reader@example.test"],subject:source().subject}}));
  const signature=createHmac("sha256",key).update(id+"."+ts+".").update(raw).digest("base64");
  const headers=new Headers({"svix-id":id,"svix-timestamp":ts,"svix-signature":"v1,"+signature});
  const result=verifyMailDeliveryWebhook(raw,headers,secret,now);
  assert.equal(result.ok,true);
  assert.equal(await receiveMailDeliveryWebhook(raw,headers,secret,now,async e=>{assert.equal(e.p_provider_message_id,provider);assert.equal(e.p_event_type,"email.delivered");return true;}),200);
  assert.equal(await receiveMailDeliveryWebhook(raw,headers,secret,now,async()=>false),503);
  assert.equal(verifyMailDeliveryWebhook(Buffer.concat([raw,Buffer.from(" ")]),headers,secret,now).ok,false);
  assert.equal(verifyMailDeliveryWebhook(raw,headers,secret,now+600000).ok,false);
});
