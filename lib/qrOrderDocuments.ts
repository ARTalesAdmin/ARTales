import { parseQrOrderAcknowledgement, renderQrOrderAcknowledgementV1, type QrOrderAcknowledgement } from "./qrOrderAcknowledgement";
import { isQrOrderId } from "./manualQrEconomicContract";

export type QrSellerAcceptance = Readonly<{
  orderId: string; acceptanceId: string; policyId: string; acceptedAt: string;
  statement: string; acknowledgement: QrOrderAcknowledgement;
}>;
export type QrPaymentReceipt = Readonly<{
  orderId: string; receiptId: string; amountMinor: number; currency: "CZK"|"EUR";
  verifiedAt: string; fulfilledAt: string; issuedAt: string; receivedAt: null;
  issuedAtCredit: number; sellerAcceptance: QrSellerAcceptance;
}>;
export type QrOrderDocumentFailure = {ok:false;reason:"not_authenticated"|"inactive_account"|"order_not_found"|
  "historical_evidence_unavailable"|"seller_acceptance_unavailable"|"payment_receipt_unavailable"|"unknown_result"};
export type QrSellerAcceptanceOutcome = {ok:true;acceptance:QrSellerAcceptance}|QrOrderDocumentFailure;
export type QrPaymentReceiptOutcome = {ok:true;receipt:QrPaymentReceipt}|QrOrderDocumentFailure;

function object(raw:unknown):Record<string,unknown>|null {
  return typeof raw==="object" && raw!==null && !Array.isArray(raw)?raw as Record<string,unknown>:null;
}
function exactKeys(r:Record<string,unknown>,keys:readonly string[]) {
  return Object.keys(r).length===keys.length && keys.every(k=>Object.prototype.hasOwnProperty.call(r,k));
}
function date(value:unknown):string|null {
  if(typeof value!=="string"||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value))return null;
  const ms=Date.parse(value);return Number.isFinite(ms)?new Date(ms).toISOString():null;
}
function failure(r:Record<string,unknown>|null):QrOrderDocumentFailure {
  if(r?.ok===false && (r.code==="order_not_found"||r.code==="historical_evidence_unavailable"||
      r.code==="seller_acceptance_unavailable"||r.code==="payment_receipt_unavailable"))return {ok:false,reason:r.code};
  return {ok:false,reason:"unknown_result"};
}
export function parseQrSellerAcceptance(raw:unknown,orderId:string):QrSellerAcceptanceOutcome {
  const r=object(raw);
  if(!isQrOrderId(orderId)||!r||r.ok!==true||r.code!=="seller_acceptance_recorded")return failure(r);
  if(!exactKeys(r,["ok","code","order_id","acceptance_id","policy_id","accepted_at","locale","statement_text","order_evidence"])||
    r.order_id!==orderId||!isQrOrderId(r.acceptance_id)||typeof r.policy_id!=="string"||
    !/^[a-z0-9][a-z0-9-]{2,100}$/.test(r.policy_id))return failure(null);
  const own=parseQrOrderAcknowledgement(r.order_evidence,orderId);
  const acceptedAt=date(r.accepted_at);
  if(!own.ok||!acceptedAt||r.locale!==own.acknowledgement.review.locale||
    Date.parse(acceptedAt)<Date.parse(own.acknowledgement.recordedAt))return failure(null);
  const statement=r.locale==="cs"?"ARTales přijímá vaši objednávku za potvrzených podmínek.":
    "ARTales accepts your order on the confirmed terms.";
  if(r.statement_text!==statement)return failure(null);
  return {ok:true,acceptance:{orderId,acceptanceId:r.acceptance_id,policyId:r.policy_id,acceptedAt,
    statement,acknowledgement:own.acknowledgement}};
}
export function parseQrPaymentReceipt(raw:unknown,orderId:string):QrPaymentReceiptOutcome {
  const r=object(raw);
  if(!isQrOrderId(orderId)||!r||r.ok!==true||r.code!=="payment_receipt_recorded")return failure(r);
  if(!exactKeys(r,["ok","code","order_id","receipt_id","amount_minor","currency","verified_at","fulfilled_at",
    "issued_at","received_at","verification_method","issued_at_credit","seller_acceptance"])||
    r.order_id!==orderId||!isQrOrderId(r.receipt_id)||r.received_at!==null||r.verification_method!=="admin_attestation")
    return failure(null);
  const accepted=parseQrSellerAcceptance(r.seller_acceptance,orderId);
  if(!accepted.ok)return failure(null);
  const verifiedAt=date(r.verified_at),fulfilledAt=date(r.fulfilled_at),issuedAt=date(r.issued_at);
  const offer=accepted.acceptance.acknowledgement.review.offer;
  const credits=offer.credit_amount??0;
  if(!verifiedAt||!fulfilledAt||!issuedAt||verifiedAt!==fulfilledAt||
     Date.parse(verifiedAt)<Date.parse(accepted.acceptance.acceptedAt)||Date.parse(issuedAt)<Date.parse(verifiedAt)||
     r.amount_minor!==offer.amount_cents||r.currency!==offer.currency||r.issued_at_credit!==credits)return failure(null);
  return {ok:true,receipt:{orderId,receiptId:r.receipt_id,amountMinor:offer.amount_cents,currency:offer.currency,
    verifiedAt,fulfilledAt,issuedAt,receivedAt:null,issuedAtCredit:credits,sellerAcceptance:accepted.acceptance}};
}
export type QrOrderDocumentKind="seller-acceptance"|"payment-receipt";
export function qrOrderDocumentFilename(orderId:string,kind:QrOrderDocumentKind):string {
  if(!isQrOrderId(orderId)||(kind!=="seller-acceptance"&&kind!=="payment-receipt"))throw new Error("Invalid order document identity");
  return "ARTales-order-"+orderId.toLowerCase()+"-"+kind+"-v1.txt";
}
export const QR_SELLER_ACCEPTANCE_FORMAT="artales-qr-seller-acceptance-v1";
export const QR_PAYMENT_RECEIPT_FORMAT="artales-qr-payment-receipt-v1";

// Keep V1 copy stable. The appended acknowledgement is the separately
// recorded earlier event; its scope disclaimer does not negate acceptance.
export function renderQrSellerAcceptanceV1(a:QrSellerAcceptance):string {
  const cs=a.acknowledgement.review.locale==="cs";
  return [
    cs?"ARTales — Potvrzení přijetí objednávky prodávajícím":"ARTales — Seller acceptance of order",
    "",a.statement,
    (cs?"Číslo objednávky: ":"Order ID: ")+a.orderId,
    (cs?"Zaznamenáno prodávajícím (UTC): ":"Recorded by seller (UTC): ")+a.acceptedAt,
    (cs?"Identifikátor přijetí: ":"Acceptance ID: ")+a.acceptanceId,
    (cs?"Verze pravidla prodávajícího: ":"Seller policy version: ")+a.policyId,
    (cs?"Formát kopie: ":"Copy format: ")+QR_SELLER_ACCEPTANCE_FORMAT,
    "",
    cs?"Tato kopie dokládá zaznamenané rozhodnutí prodávajícího. Sama nedokládá datum doručení zákazníkovi, přesný okamžik právního uzavření smlouvy, platbu ani plnění.":
      "This copy records the seller's acceptance decision. It does not by itself establish the time of communication to the customer, the exact legal conclusion time, payment or supply.",
    "",cs?"PŘÍLOHA: PŮVODNÍ POTVRZENÍ DORUČENÍ OBJEDNÁVKY":"APPENDIX: ORIGINAL ORDER RECEIPT ACKNOWLEDGEMENT",
    cs?"Následující samostatný dokument zachycuje dřívější odeslání objednávky. Jeho omezení se vztahují k tomuto původnímu záznamu.":
      "The following separate document records the earlier order submission. Its scope limitations relate to that original event.",
    "",renderQrOrderAcknowledgementV1(a.acknowledgement)
  ].join("\n");
}
export function renderQrPaymentReceiptV1(r:QrPaymentReceipt):string {
  const a=r.sellerAcceptance,{review}=a.acknowledgement,{merchant,offer}=review,cs=review.locale==="cs";
  const amount=Math.floor(r.amountMinor/100)+(cs?",":".")+String(r.amountMinor%100).padStart(2,"0")+" "+r.currency;
  return [
    cs?"ARTales — Potvrzení ověřené platby":"ARTales — Verified payment confirmation",
    "",
    cs?"Prodávající potvrdil ověření níže uvedené platby a evidované vyřízení objednávky.":
      "The seller recorded verification of the payment below and fulfillment of the order.",
    (cs?"Číslo objednávky: ":"Order ID: ")+r.orderId,
    (cs?"Číslo dokladu: ":"Receipt ID: ")+r.receiptId,
    (cs?"Datum vydání záznamu (UTC): ":"Record issued (UTC): ")+r.issuedAt,
    (cs?"Přijetí objednávky zaznamenáno (UTC): ":"Seller acceptance recorded (UTC): ")+a.acceptedAt,
    (cs?"Ověření platby (UTC): ":"Payment verified (UTC): ")+r.verifiedAt,
    (cs?"Vyřízení objednávky (UTC): ":"Fulfillment recorded (UTC): ")+r.fulfilledAt,
    cs?"Přesné datum přijetí peněz na účet není v evidenci doloženo. Čas ověření není datem připsání peněz.":
      "The exact bank arrival date is not recorded. The verification time is not the bank arrival date.",
    (cs?"Formát kopie: ":"Copy format: ")+QR_PAYMENT_RECEIPT_FORMAT,
    "",cs?"PRODÁVAJÍCÍ":"SELLER",merchant.legalName+" · "+merchant.brand,
    (cs?"IČO: ":"Business ID: ")+merchant.registrationNumber,
    merchant.street+", "+merchant.postalCode+" "+merchant.city+", "+merchant.countryCode,
    merchant.email+" · "+merchant.phone,
    (cs?"Verze prodávajícího: ":"Seller version: ")+merchant.id,
    "",cs?"PLATBA A VYŘÍZENÍ":"PAYMENT AND FULFILLMENT",offer.title,
    (cs?"Množství: ":"Quantity: ")+"1",
    (cs?"Ověřená částka: ":"Verified amount: ")+amount,
    (cs?"Země zákazníka: ":"Customer country: ")+offer.country,
    (cs?"Způsob platby: ":"Payment method: ")+(offer.rail==="cz_domestic_qr"?"QR / CZK":"SEPA QR / EUR"),
    (cs?"Způsob ověření: ":"Verification method: ")+(cs?"Ruční ověření prodávajícím":"Manual seller verification"),
    offer.kind==="credit_topup"?(cs?"Původně připsané kredity: ":"Originally issued credits: ")+r.issuedAtCredit+" AT":
      (cs?"Jednorázová dobrovolná podpora bez připsání AT.":"One-time voluntary support with no AT issuance."),
    (cs?"Identifikátor přijetí: ":"Acceptance ID: ")+a.acceptanceId,
    (cs?"Verze obchodních podmínek: ":"Terms version: ")+review.terms.id,
    "SHA-256: "+review.terms.sha256,
    "",
    cs?"Tato kopie zachycuje původní ověřenou platbu a vyřízení. Nejde o daňový doklad ani o potvrzení aktuálního zůstatku, následného storna či vrácení peněz.":
      "This copy records the original verified payment and fulfillment. It is not a tax invoice, current balance statement, or evidence of any later cancellation or refund.",
    ""
  ].join("\n");
}
