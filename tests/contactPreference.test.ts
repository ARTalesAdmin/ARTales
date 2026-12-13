import {test} from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {parseContactChannel} from "../lib/contactPreference";
test("only explicit supported choices are accepted",()=>{
  assert.equal(parseContactChannel("email"),"email");
  assert.equal(parseContactChannel("inbox"),"inbox");
  for(const value of [null,undefined,"","sms","EMAIL",true,{},["inbox"]])assert.equal(parseContactChannel(value),null);
});
test("first-choice panel is account scoped, conditional and cannot overwrite a confirmed choice",()=>{
  const read=(p:string)=>readFileSync(p,"utf8");
  const a=read("app/account/settings/contactActions.ts");
  assert.match(a,/getCurrentProfile\(\)/);
  assert.match(a,/\.eq\("id",profile\.id\)\.eq\("is_active",true\)/);
  assert.match(a,/if\(firstOnly\)query=query\.is\("preferred_contact_channel",null\)/);
  assert.doesNotMatch(a,/createAdminClient/);
  const h=read("components/public/PublicHeader.tsx");
  assert.match(h,/contact\?\.available && contact\.channel===null/);
  const panel=read("components/account/ContactPreferencePanel.tsx");
  assert.match(panel,/if\(state\.saved\)return null/);
  assert.match(panel,/disabled=\{!channel\|\|pending\}/);
  assert.doesNotMatch(panel,/localStorage|sessionStorage/);
  assert.match(read("app/account/settings/page.tsx"),/action=\{updateContactPreference\}/);
});
