import {isInboxId} from "./inboxContract";
export const choices=["alternative_at","replacement_payment","unwind_review"] as const;
export type Choice=typeof choices[number];
export type OfferStatus="awaiting_choice"|"recorded"|"stale"|"closed";
export function isChoice(v:unknown):v is Choice{return typeof v==="string"&&choices.includes(v as Choice);}
function obj(v:unknown):Record<string,unknown>{if(!v||typeof v!=="object"||Array.isArray(v))throw new Error("Invalid offer result");return v as Record<string,unknown>;}
function id(v:unknown){if(!isInboxId(v))throw new Error("Invalid offer identity");return v;}
function n(v:unknown){if(typeof v!=="number"||!Number.isSafeInteger(v)||v<0)throw new Error("Invalid offer amount");return v;}
function count(v:unknown){if(typeof v!=="string"||!/^\d+$/.test(v))throw new Error("Invalid count");return n(Number(v));}
function date(v:unknown){if(typeof v!=="string"||!Number.isFinite(Date.parse(v)))throw new Error("Invalid date");return v;}
export function parseOffer(v:unknown){
 const r=obj(v);const issued=n(r.issued_at),held=n(r.held_at),reversed=n(r.reversed_at),consumed=n(r.consumed_at);
 if(issued<=0||issued!==held+reversed+consumed||(r.currency!=="EUR"&&r.currency!=="CZK")||
  (r.choice!==null&&!isChoice(r.choice))||(r.status!=="awaiting_choice"&&r.status!=="recorded"&&r.status!=="stale"&&r.status!=="closed")||
  (r.choice===null)!==(r.recorded_at===null)||(r.status==="recorded"&&r.choice===null)||(r.status==="awaiting_choice"&&r.choice!==null))throw new Error("Inconsistent offer");
 const version=n(r.version);if(version<1)throw new Error("Invalid offer version");
 const paymentFollowup=r.payment_followup===null?null:parsePaymentFollowup(r.payment_followup);
 const creditFollowup=r.credit_followup===null?null:parseCreditFollowup(r.credit_followup);
 const bookUnwind=r.book_unwind===null?null:parseBookUnwind(r.book_unwind);
 const membershipUnwind=r.membership_unwind===null?null:parseMembershipUnwind(r.membership_unwind);
 const membershipReturnAt=r.membership_return_at===null?null:n(r.membership_return_at);
 if(typeof r.membership_unwind_eligible!=="boolean")throw new Error("Invalid membership cancellation eligibility");
 if(membershipUnwind&&(paymentFollowup||creditFollowup||bookUnwind||r.status!=="closed"||r.choice!=="unwind_review"||
    membershipUnwind.membershipCount!==r.memberships||membershipUnwind.bookCount!==n(r.books)+n(r.member_books)||
    membershipUnwind.removedAt!==held||membershipUnwind.returnedAt!==membershipReturnAt||r.membership_pending!==false))throw new Error("Inconsistent membership cancellation");
 if(typeof r.book_unwind_eligible!=="boolean")throw new Error("Invalid book cancellation eligibility");
 if(bookUnwind&&(paymentFollowup||creditFollowup||r.status!=="closed"||r.choice!=="unwind_review"||
    bookUnwind.bookCount!==consumed||bookUnwind.bookCount!==r.books||bookUnwind.removedAt!==held||r.membership_pending!==false))
   throw new Error("Inconsistent book cancellation");
 if(typeof r.commercial_loss!=="boolean"||(r.commercial_loss&&(r.status!=="closed"||r.membership_pending!==false||paymentFollowup||creditFollowup||bookUnwind||membershipUnwind)))throw new Error("Invalid commercial loss state");
 if(typeof r.alternative_supported!=="boolean"||typeof r.membership_pending!=="boolean")throw new Error("Invalid alternative AT eligibility");
 const alternativeAvailable=count(r.alternative_available_at);
 if(creditFollowup&&(paymentFollowup||r.status!=="closed"||r.choice!=="alternative_at"||creditFollowup.settledAtCredit!==consumed||
   creditFollowup.removedAt!==held))throw new Error("Inconsistent credit follow-up");
 if(paymentFollowup&&(r.status!=="closed"||r.choice!=="replacement_payment"||reversed<=0||
   paymentFollowup.amountMinor!==r.replacement_minor||paymentFollowup.currency!==r.currency||paymentFollowup.settledAtCredit!==consumed))throw new Error("Inconsistent payment follow-up");
 return {id:id(r.id),caseId:id(r.case_id),version,createdAt:date(r.created_at),issued,held,reversed,consumed,
  replacementMinor:r.replacement_minor===null?null:n(r.replacement_minor),currency:r.currency,
  books:n(r.books),memberships:n(r.memberships),memberBooks:n(r.member_books),choice:r.choice as Choice|null,
  status:r.status as OfferStatus,commercialLoss:r.commercial_loss,paymentFollowup,creditFollowup,bookUnwind,membershipUnwind,membershipReturnAt,membershipUnwindEligible:r.membership_unwind_eligible,bookUnwindEligible:r.book_unwind_eligible,alternativeAvailable,alternativeSupported:r.alternative_supported,membershipPending:r.membership_pending,recordedAt:r.recorded_at===null?null:date(r.recorded_at)};
}
export type Offer=ReturnType<typeof parseOffer>;
export function parseOwnOffers(v:unknown){
 const r=obj(v);if(r.ok!==true||!Array.isArray(r.offers)||r.offers.length>20)throw new Error("Offers unavailable");
 const total=count(r.total),pending=count(r.pending),available=count(r.available_at);
 if(pending>total||r.offers.length>total)throw new Error("Invalid offer counts");
 return {total,pending,available,offers:r.offers.map(parseOffer)};
}
export function parseAdminOffer(v:unknown,caseId:string){
 const r=obj(v);if(r.ok!==true)throw new Error("Offer unavailable");
 if(r.offer===null)return null;
 const f=parseOffer(r.offer);if(f.caseId!==caseId)throw new Error("Wrong case");return f;
}
export function parsePublishedOffer(v:unknown){const r=obj(v);if(r.ok!==true||n(r.version)<1)throw new Error("Offer not confirmed");return id(r.offer_id);}
export function parseChoiceResult(v:unknown,offerId:string,choice:Choice){const r=obj(v);if(r.ok!==true||r.offer_id!==offerId||r.choice!==choice||r.economic_effect!=="none")throw new Error("Choice not confirmed");return date(r.recorded_at);}

function parsePaymentFollowup(v:unknown){
 const r=obj(v);const amountMinor=n(r.amount_minor),settledAtCredit=n(r.settled_at_credit);
 if(!amountMinor||!settledAtCredit||(r.currency!=="EUR"&&r.currency!=="CZK"))throw new Error("Invalid payment follow-up");
 return {id:id(r.id),amountMinor,currency:r.currency,settledAtCredit,recordedAt:date(r.recorded_at)};
}
export function parseConfirmedPayment(v:unknown,caseId:string,offerId:string){
 const r=obj(v);
 if(r.ok!==true||r.code!=="replacement_confirmed"||r.case_id!==caseId||r.offer_id!==offerId||r.new_at!==0||
   r.external_refund!=="not_performed"||!n(r.amount_minor)||!n(r.settled_at_credit)||(r.currency!=="EUR"&&r.currency!=="CZK"))throw new Error("Payment not confirmed");
 return id(r.followup_id);
}

function parseCreditFollowup(v:unknown){
 const r=obj(v);const settledAtCredit=n(r.settled_at_credit);
 if(!settledAtCredit)throw new Error("Invalid credit follow-up");
 return {id:id(r.id),settledAtCredit,removedAt:n(r.removed_at),recordedAt:date(r.recorded_at)};
}
export function parseConfirmedCredit(v:unknown,caseId:string,offerId:string){
 const r=obj(v);
 if(r.ok!==true||r.code!=="credit_confirmed"||r.case_id!==caseId||r.offer_id!==offerId||
   r.external_refund!=="not_performed"||!n(r.settled_at_credit))throw new Error("Credit settlement not confirmed");
 return {id:id(r.followup_id),debitId:id(r.debit_id),settledAtCredit:n(r.settled_at_credit),removedAt:n(r.removed_at)};
}
export function parseReconciliationDependencies(v:unknown,caseId:string){
 const r=obj(v);if(r.ok!==true||r.case_id!==caseId||!Array.isArray(r.links))throw new Error("Funding links unavailable");
 return r.links.map(value=>{const x=obj(value),quantity=n(x.quantity);if(!quantity)throw new Error("Invalid funding link");
   return {caseId:id(x.settlement_case_id),debitId:id(x.original_debit_id),entitlementId:id(x.entitlement_id),
    allowanceId:x.allowance_id===null?null:id(x.allowance_id),quantity};});
}

function parseBookUnwind(v:unknown){
 const r=obj(v);const bookCount=n(r.book_count);if(!bookCount)throw new Error("Invalid book cancellation");
 return {id:id(r.id),bookCount,removedAt:n(r.removed_at),recordedAt:date(r.recorded_at)};
}
export function parseConfirmedBookUnwind(v:unknown,caseId:string,offerId:string){
 const r=obj(v);
 if(r.ok!==true||r.code!=="books_cancelled"||r.case_id!==caseId||r.offer_id!==offerId||
   r.external_refund!=="not_performed"||!n(r.book_count))throw new Error("Book cancellation not confirmed");
 return {id:id(r.unwind_id),bookCount:n(r.book_count),removedAt:n(r.removed_at)};
}

function parseMembershipUnwind(v:unknown){
 const r=obj(v);const membershipCount=n(r.membership_count);
 if(!membershipCount)throw new Error("Invalid membership cancellation");
 return {id:id(r.id),membershipCount,bookCount:n(r.book_count),removedUnlocks:n(r.removed_unlocks),returnedAt:n(r.returned_at),removedAt:n(r.removed_at),recordedAt:date(r.recorded_at)};
}
export function parseConfirmedMembershipUnwind(v:unknown,caseId:string,offerId:string){
 const r=obj(v);
 if(r.ok!==true||r.code!=="membership_cancelled"||r.case_id!==caseId||r.offer_id!==offerId||
   r.external_refund!=="not_performed"||!n(r.membership_count))throw new Error("Membership cancellation not confirmed");
 return {id:id(r.unwind_id),membershipCount:n(r.membership_count),bookCount:n(r.book_count),removedUnlocks:n(r.removed_unlocks),returnedAt:n(r.returned_at),removedAt:n(r.removed_at)};
}

function parseElapsedLossQuote(v:unknown){
 const r=obj(v);const acceptedAt=n(r.accepted_at),membershipCount=n(r.membership_count);
 if(!acceptedAt||!membershipCount||typeof r.review_digest!=="string"||!/^[0-9a-f]{64}$/.test(r.review_digest))throw new Error("Invalid loss evidence");
 return {acceptedAt,removedAt:n(r.removed_at),previouslyReversedAt:n(r.previously_reversed_at),membershipCount,bookCount:n(r.book_count),retainedUnlocks:n(r.retained_unlocks),reviewDigest:r.review_digest};
}
function parseElapsedLossReceipt(v:unknown){
 const r=obj(v);
 if(typeof r.review_ref!=="string"||!/^[A-Za-z0-9._:-]{8,100}$/.test(r.review_ref))throw new Error("Invalid loss review reference");
 return {...parseElapsedLossQuote(r),id:id(r.id),recordedAt:date(r.recorded_at),reviewRef:r.review_ref};
}
export function parseElapsedLossReview(v:unknown,caseId:string){
 const r=obj(v);
 if(r.ok!==true||r.case_id!==caseId||!["not_applicable","resolved_otherwise","review_required","eligible","closed"].includes(String(r.status)))throw new Error("Loss review unavailable");
 const quote=r.quote===null?null:parseElapsedLossQuote(r.quote),loss=r.loss===null?null:parseElapsedLossReceipt(r.loss);
 if((r.status==="eligible")!==(quote!==null)||(r.status==="closed")!==(loss!==null))throw new Error("Inconsistent loss review");
 return {status:r.status as "not_applicable"|"resolved_otherwise"|"review_required"|"eligible"|"closed",quote,loss};
}
export function parseConfirmedElapsedLoss(v:unknown,caseId:string){
 const r=obj(v);
 if(r.ok!==true||r.case_id!==caseId||r.code!=="commercial_loss_accepted"||r.external_refund!=="not_performed")throw new Error("Loss not confirmed");
 return parseElapsedLossReceipt(r.loss);
}
