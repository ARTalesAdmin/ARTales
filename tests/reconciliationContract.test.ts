import {test} from "node:test";
import assert from "node:assert/strict";
import {parseOffer,parseOwnOffers,parseChoiceResult,parseConfirmedPayment,parseConfirmedCredit,parseReconciliationDependencies} from "../lib/reconciliationContract";
const id="c5100000-0000-4000-8000-000000000001";
const sample={id,case_id:id,version:1,created_at:"2026-12-08T12:00:00Z",issued_at:5,held_at:4,reversed_at:0,consumed_at:1,
 replacement_minor:500,currency:"EUR",books:1,memberships:0,member_books:0,choice:null,recorded_at:null,status:"awaiting_choice",payment_followup:null,credit_followup:null,alternative_supported:true,alternative_available_at:"3",membership_pending:false};
test("immutable offer quantities and response contract",()=>{
 assert.equal(parseOffer(sample).consumed,1);
 assert.throws(()=>parseOffer({...sample,held_at:5}));
 assert.throws(()=>parseOffer({...sample,choice:"alternative_at"}));
 assert.equal(parseOwnOffers({ok:true,total:"1",pending:"1",available_at:"3",offers:[sample]}).available,3);
 assert.throws(()=>parseOwnOffers({ok:true,total:"1",pending:"2",available_at:"3",offers:[sample]}));
 assert.equal(parseChoiceResult({ok:true,offer_id:id,choice:"alternative_at",economic_effect:"none",recorded_at:sample.created_at},id,"alternative_at"),sample.created_at);
 assert.throws(()=>parseChoiceResult({ok:true,offer_id:id,choice:"alternative_at",economic_effect:"debited",recorded_at:sample.created_at},id,"alternative_at"));
});

test("partial replacement receipt is closed, exact, and never new AT",()=>{
 const paid={id,amount_minor:100,currency:"EUR",settled_at_credit:1,recorded_at:sample.created_at};
 const offer={...sample,held_at:0,reversed_at:4,replacement_minor:100,choice:"replacement_payment",recorded_at:sample.created_at,status:"closed",payment_followup:paid};
 assert.equal(parseOffer(offer).paymentFollowup?.amountMinor,100);
 assert.throws(()=>parseOffer({...offer,payment_followup:{...paid,amount_minor:500}}));
 assert.throws(()=>parseOffer({...offer,status:"recorded"}));
 const result={ok:true,code:"replacement_confirmed",case_id:id,offer_id:id,followup_id:id,amount_minor:100,currency:"EUR",settled_at_credit:1,new_at:0,external_refund:"not_performed"};
 assert.equal(parseConfirmedPayment(result,id,id),id);
 assert.throws(()=>parseConfirmedPayment({...result,new_at:1},id,id));
});

test("alternative AT receipt preserves exact used and removed quantity",()=>{
 const receipt={id,settled_at_credit:1,removed_at:4,recorded_at:sample.created_at};
 const offer={...sample,choice:"alternative_at",recorded_at:sample.created_at,status:"closed",credit_followup:receipt};
 assert.equal(parseOffer(offer).creditFollowup?.removedAt,4);
 assert.throws(()=>parseOffer({...offer,credit_followup:{...receipt,settled_at_credit:2}}));
 const result={ok:true,code:"credit_confirmed",case_id:id,offer_id:id,followup_id:id,debit_id:id,settled_at_credit:1,removed_at:4,external_refund:"not_performed"};
 assert.equal(parseConfirmedCredit(result,id,id).settledAtCredit,1);
 assert.throws(()=>parseConfirmedCredit({...result,settled_at_credit:0},id,id));
 assert.equal(parseReconciliationDependencies({ok:true,case_id:id,links:[{settlement_case_id:id,original_debit_id:id,entitlement_id:id,allowance_id:null,quantity:1}]},id)[0].quantity,1);
});

test("a resolved payment can still have an open membership pause",()=>{
 assert.equal(parseOffer({...sample,status:"closed",membership_pending:true}).membershipPending,true);
 assert.throws(()=>parseOffer({...sample,membership_pending:undefined}));
});
