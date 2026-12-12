import {test} from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {parseInboxUnread,parseInboxPage,parseInboxCursor,parseInboxRead} from "../lib/inboxContract";
const id="c4100000-0000-4000-8000-000000000001";
const at="2026-12-08T10:00:00.123456+00:00";
const msg={id,category:"welcome",subject_cs:"A",subject_en:"B",body_cs:"C",body_en:"D",created_at:at,read_at:null,action_required:false,destination:"library"};
test("exact unread count, unknown is not zero",()=>{
  assert.equal(parseInboxUnread({ok:true,unread:"1103"}),1103);
  for(const bad of [{ok:false,unread:"0"},{ok:true,unread:0},{ok:true,unread:"9007199254740992"},null])assert.throws(()=>parseInboxUnread(bad));
});
test("Inbox page and cursors preserve exact timestamp and allow only safe destinations",()=>{
  const result=parseInboxPage({ok:true,messages:[msg],has_more:true},1);
  assert.deepEqual(result.next,{createdAt:at,id});
  assert.deepEqual(parseInboxCursor(at,id),result.next);
  assert.equal(parseInboxCursor("bad",id),null);
  for(const bad of [{...msg,destination:"https://other.invalid"},{...msg,read_at:"bad"},{...msg,action_required:null},{...msg,category:"unknown"}])
    assert.throws(()=>parseInboxPage({ok:true,messages:[bad],has_more:false},20));
  assert.throws(()=>parseInboxPage({ok:true,messages:[msg,msg],has_more:false},20));
  assert.equal(parseInboxPage({ok:true,messages:[{...msg,action_required:true,read_at:at}],has_more:false},20).messages[0].actionRequired,true);
});
test("read receipt is exact and not a customer decision",()=>{
  assert.equal(parseInboxRead({ok:true,message_id:id,read_at:at},id),at);
  assert.throws(()=>parseInboxRead({ok:true,message_id:"other",read_at:at},id));
  const read=(p:string)=>readFileSync(p,"utf8");
  assert.doesNotMatch(read("lib/inboxServer.ts"),/createAdminClient|service_role/);
  assert.match(read("app/account/inbox/actions.ts"),/await requireAccountProfile\(\)/);
  assert.match(read("components/public/PublicHeader.tsx"),/profile\?\.is_active === true \? await getInboxUnreadCount/);
  assert.match(read("components/account/AccountNav.tsx"),/getInboxUnreadCount/);
  assert.doesNotMatch(read("app/account/inbox/page.tsx"),/grantWelcomeUnlock|dangerouslySetInnerHTML/);
});

test("document Inbox links are typed order identities, not arbitrary URLs",()=>{
  const qr={...msg,category:"transaction",destination:null,qr_order_id:id};
  const parse=(m:unknown)=>parseInboxPage({ok:true,messages:[m],has_more:false},20).messages[0];
  assert.equal(parse(qr).qrOrderId,id);
  assert.equal(parse(msg).qrOrderId,null);
  assert.equal(parse({...msg,qr_order_id:null}).qrOrderId,null);
  for(const bad of [{...qr,qr_order_id:"https://other.invalid"},{...qr,qr_order_id:"../other"},
    {...qr,category:"welcome"},{...qr,destination:"credits"},{...qr,action_required:true}])assert.throws(()=>parse(bad));
  const page=readFileSync("app/account/inbox/page.tsx","utf8");
  assert.match(page,/\/checkout\/qr\?order=\$\{encodeURIComponent\(message\.qrOrderId\)\}/);
});
