import {test} from "node:test";
import assert from "node:assert/strict";
import {parseOffer,parseOwnOffers,parseChoiceResult,parseConfirmedPayment,parseConfirmedCredit,parseReconciliationDependencies,parseConfirmedBookUnwind,parseConfirmedMembershipUnwind,parseElapsedLossReview,parseConfirmedElapsedLoss} from "../lib/reconciliationContract";
const id="c5100000-0000-4000-8000-000000000001";
const sample={id,case_id:id,version:1,created_at:"2026-12-08T12:00:00Z",issued_at:5,held_at:4,reversed_at:0,consumed_at:1,
 replacement_minor:500,currency:"EUR",books:1,memberships:0,member_books:0,choice:null,recorded_at:null,status:"awaiting_choice",payment_followup:null,credit_followup:null,alternative_supported:true,alternative_available_at:"3",membership_pending:false,book_unwind:null,book_unwind_eligible:true,membership_unwind:null,membership_unwind_eligible:false,membership_return_at:0,commercial_loss:false};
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

test("book cancellation is exact and excludes membership and replacement receipts",()=>{
 const receipt={id,book_count:1,removed_at:4,recorded_at:sample.created_at};
 const offer={...sample,status:"closed",choice:"unwind_review",recorded_at:sample.created_at,book_unwind:receipt};
 assert.equal(parseOffer(offer).bookUnwind?.bookCount,1);
 assert.throws(()=>parseOffer({...offer,book_unwind:{...receipt,book_count:2}}));
 assert.throws(()=>parseOffer({...offer,membership_pending:true}));
 assert.equal(parseConfirmedBookUnwind({ok:true,code:"books_cancelled",case_id:id,offer_id:id,unwind_id:id,book_count:1,removed_at:4,external_refund:"not_performed"},id,id).removedAt,4);
});

test("membership cancellation receipt requires exact counts and terminal pause",()=>{
 const receipt={id,membership_count:1,book_count:1,removed_unlocks:1,returned_at:0,removed_at:3,recorded_at:sample.created_at};
 const offer={...sample,held_at:3,consumed_at:2,books:0,memberships:1,member_books:1,status:"closed",choice:"unwind_review",recorded_at:sample.created_at,membership_unwind:receipt};
 assert.equal(parseOffer(offer).membershipUnwind?.removedUnlocks,1);
 assert.throws(()=>parseOffer({...offer,membership_pending:true}));
 assert.throws(()=>parseOffer({...offer,membership_unwind:{...receipt,book_count:2}}));
 assert.equal(parseConfirmedMembershipUnwind({ok:true,code:"membership_cancelled",case_id:id,offer_id:id,unwind_id:id,membership_count:1,book_count:1,removed_unlocks:1,returned_at:0,removed_at:3,external_refund:"not_performed"},id,id).removedUnlocks,1);
});

test("mixed cancellation binds exact returned AT to the accepted offer",()=>{
 const receipt={id,membership_count:1,book_count:0,removed_unlocks:2,returned_at:1,removed_at:4,recorded_at:sample.created_at};
 const offer={...sample,books:0,memberships:1,member_books:0,status:"closed",choice:"unwind_review",recorded_at:sample.created_at,membership_return_at:1,membership_unwind:receipt};
 assert.equal(parseOffer(offer).membershipUnwind?.returnedAt,1);
 assert.throws(()=>parseOffer({...offer,membership_return_at:2}));
 assert.throws(()=>parseOffer({...offer,membership_return_at:null}));
});

test("elapsed loss is a distinct confirmed closure, not payment or refund",()=>{
 const quote={accepted_at:1,removed_at:4,previously_reversed_at:0,membership_count:1,book_count:2,retained_unlocks:3,review_digest:"a".repeat(64)};
 const loss={...quote,id,review_ref:"review-loss-590",recorded_at:sample.created_at};
 assert.equal(parseElapsedLossReview({ok:true,case_id:id,status:"eligible",quote,loss:null},id).quote?.acceptedAt,1);
 assert.equal(parseElapsedLossReview({ok:true,case_id:id,status:"eligible",quote,loss:null},id).quote?.retainedUnlocks,3);
 assert.throws(()=>parseElapsedLossReview({ok:true,case_id:id,status:"eligible",quote:{...quote,retained_unlocks:-1},loss:null},id));
 assert.equal(parseConfirmedElapsedLoss({ok:true,code:"commercial_loss_accepted",case_id:id,loss,external_refund:"not_performed"},id).bookCount,2);
 assert.throws(()=>parseElapsedLossReview({ok:true,case_id:id,status:"closed",quote,loss:null},id));
 assert.throws(()=>parseElapsedLossReview({ok:true,case_id:id,status:"eligible",quote:{...quote,review_digest:"wrong"},loss:null},id));
 assert.throws(()=>parseConfirmedElapsedLoss({ok:true,code:"commercial_loss_accepted",case_id:id,loss,external_refund:"performed"},id));
 assert.equal(parseOffer({...sample,status:"closed",commercial_loss:true}).commercialLoss,true);
 assert.throws(()=>parseOffer({...sample,commercial_loss:true}));
});
