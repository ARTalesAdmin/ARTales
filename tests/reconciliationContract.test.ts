import {test} from "node:test";
import assert from "node:assert/strict";
import {parseOffer,parseOwnOffers,parseChoiceResult} from "../lib/reconciliationContract";
const id="c5100000-0000-4000-8000-000000000001";
const sample={id,case_id:id,version:1,created_at:"2026-12-08T12:00:00Z",issued_at:5,held_at:4,reversed_at:0,consumed_at:1,
 replacement_minor:500,currency:"EUR",books:1,memberships:0,member_books:0,choice:null,recorded_at:null,status:"awaiting_choice"};
test("immutable offer quantities and response contract",()=>{
 assert.equal(parseOffer(sample).consumed,1);
 assert.throws(()=>parseOffer({...sample,held_at:5}));
 assert.throws(()=>parseOffer({...sample,choice:"alternative_at"}));
 assert.equal(parseOwnOffers({ok:true,total:"1",pending:"1",available_at:"3",offers:[sample]}).available,3);
 assert.throws(()=>parseOwnOffers({ok:true,total:"1",pending:"2",available_at:"3",offers:[sample]}));
 assert.equal(parseChoiceResult({ok:true,offer_id:id,choice:"alternative_at",economic_effect:"none",recorded_at:sample.created_at},id,"alternative_at"),sample.created_at);
 assert.throws(()=>parseChoiceResult({ok:true,offer_id:id,choice:"alternative_at",economic_effect:"debited",recorded_at:sample.created_at},id,"alternative_at"));
});
