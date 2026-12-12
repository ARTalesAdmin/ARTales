import { parseQrContractReview, type QrContractReview } from "./qrContractCheckout";
import { isQrOrderId } from "./manualQrEconomicContract";

export type QrOrderAcknowledgement = Readonly<{
  orderId: string;
  evidenceId: string;
  recordedAt: string;
  review: QrContractReview;
}>;
export type QrAcknowledgementFailure = "not_authenticated" | "inactive_account" | "order_not_found" |
  "historical_evidence_unavailable" | "unknown_result";
export type QrAcknowledgementOutcome = { ok: true; acknowledgement: QrOrderAcknowledgement } |
  { ok: false; reason: QrAcknowledgementFailure };

function record(value: unknown): Record<string,unknown> | null {
  return typeof value==="object" && value!==null && !Array.isArray(value)?value as Record<string,unknown>:null;
}
function canonicalDate(value: unknown): string | null {
  if (typeof value!=="string" ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)) return null;
  const ms=Date.parse(value);
  return Number.isFinite(ms)?new Date(ms).toISOString():null;
}
function singleLine(value: string): boolean {
  return !/[\x00-\x1f\x7f\u2028\u2029]/.test(value);
}
export function parseQrOrderAcknowledgement(raw: unknown, expectedOrderId: string): QrAcknowledgementOutcome {
  const unknown={ok:false,reason:"unknown_result"} as const;
  if (!isQrOrderId(expectedOrderId)) return unknown;
  const r=record(raw);
  if (r?.ok===false && (r.code==="order_not_found" || r.code==="historical_evidence_unavailable"))
    return {ok:false,reason:r.code};
  if (!r || r.ok!==true || r.code!=="order_confirmation_recorded" || r.order_id!==expectedOrderId ||
      !isQrOrderId(r.evidence_id) || r.terms_accepted!==true || r.binding_action_confirmed!==true) return unknown;
  // This RPC contains customer confirmation only. Do not silently interpret
  // additional acceptance/payment/supply/delivery claims as acknowledgement.
  const expectedKeys=["ok","code","order_id","evidence_id","confirmed_at","terms_accepted","binding_action_confirmed","review"];
  if (Object.keys(r).length!==expectedKeys.length ||
      !expectedKeys.every(k=>Object.prototype.hasOwnProperty.call(r,k))) return unknown;
  const review=parseQrContractReview(r.review), recordedAt=canonicalDate(r.confirmed_at);
  if (!review || !recordedAt || !canonicalDate(review.prepared_at) || !canonicalDate(review.expires_at) ||
      Date.parse(recordedAt)<Date.parse(review.prepared_at) || Date.parse(recordedAt)>Date.parse(review.expires_at) ||
      !singleLine(review.offer.title) || !Object.values(review.merchant).every(singleLine)) return unknown;
  return {ok:true,acknowledgement:{orderId:expectedOrderId,evidenceId:r.evidence_id,recordedAt,review}};
}

export const QR_ORDER_ACKNOWLEDGEMENT_FORMAT="artales-qr-order-acknowledgement-v1";
export function qrOrderAcknowledgementFilename(orderId: string): string {
  if (!isQrOrderId(orderId)) throw new Error("Invalid order identity");
  return "ARTales-order-"+orderId.toLowerCase()+"-acknowledgement-v1.txt";
}
function amount(minor: number,currency: string,cs: boolean): string {
  const whole=Math.floor(minor/100), fraction=String(minor%100).padStart(2,"0");
  return whole+(cs?",":".")+fraction+" "+currency;
}

/** Fixed V1 text projection of the immutable order evidence. Keep this
 * renderer unchanged for V1; introduce a new explicit format if it evolves.
 * No mutable profile/pricebook, current time, payment status or new identity.
 * This is an on-demand copy, not evidence that it has been sent or received.
 */
export function renderQrOrderAcknowledgementV1(ack: QrOrderAcknowledgement): string {
  const {review}=ack, {merchant,offer}=review, cs=review.locale==="cs";
  const lines=[
    cs?"ARTales — Potvrzení doručení objednávky":"ARTales — Order receipt acknowledgement",
    "",
    cs?"ARTales zaznamenalo odeslání níže uvedené objednávky zákazníkem.":"ARTales recorded submission of the order below by the customer.",
    cs?"Tato kopie nepotvrzuje přijetí objednávky prodávajícím, vznik smlouvy, přijetí platby ani poskytnutí plnění. Nejde o doklad o zaplacení ani daňový doklad. Stav objednávky se mohl následně změnit.":
      "This copy does not confirm seller acceptance, contract conclusion, receipt of payment or supply. It is not proof of payment or a tax invoice. The order status may subsequently have changed.",
    "",
    (cs?"Číslo objednávky: ":"Order ID: ")+ack.orderId,
    (cs?"Zaznamenáno (UTC): ":"Recorded (UTC): ")+ack.recordedAt,
    (cs?"Identifikátor záznamu: ":"Evidence ID: ")+ack.evidenceId,
    (cs?"Formát kopie: ":"Copy format: ")+QR_ORDER_ACKNOWLEDGEMENT_FORMAT,
    "",
    cs?"PRODÁVAJÍCÍ":"SELLER",
    merchant.legalName+" · "+merchant.brand,
    (cs?"IČO: ":"Business ID: ")+merchant.registrationNumber,
    merchant.street+", "+merchant.postalCode+" "+merchant.city+", "+merchant.countryCode,
    merchant.email+" · "+merchant.phone,
    (cs?"Verze prodávajícího: ":"Seller version: ")+merchant.id,
    "",
    cs?"POTVRZENÁ NABÍDKA":"CONFIRMED OFFER",
    offer.title,
    (cs?"Balíček: ":"Package: ")+offer.package_code,
    (cs?"Množství: ":"Quantity: ")+"1",
    (cs?"Celková částka při odeslání: ":"Total amount at submission: ")+amount(offer.amount_cents,offer.currency,cs),
    (cs?"Země zákazníka: ":"Customer country: ")+offer.country,
    (cs?"Způsob platby: ":"Payment method: ")+(offer.rail==="cz_domestic_qr"?"QR / CZK":"SEPA QR / EUR"),
    offer.kind==="credit_topup"
      ?(cs?"Objednané kredity: ":"Ordered credits: ")+offer.credit_amount+" AT"
      :(cs?"Jednorázová dobrovolná podpora bez nároku na AT, knihu či členství.":"One-time voluntary support without an entitlement to AT, a book or membership."),
    "",
    cs?"ZAZNAMENANÉ POTVRZENÍ ZÁKAZNÍKA":"RECORDED CUSTOMER CONFIRMATION",
    review.terms_action_text,
    review.binding_action_text,
    cs?"Žádost o okamžité plnění nebyla tímto potvrzením zaznamenána; z tohoto záznamu nelze dovodit vzdání se práva na odstoupení.":
      "This confirmation did not record an early-supply request; no waiver of withdrawal rights can be inferred from this record.",
    (cs?"Identifikátor nabídky: ":"Review ID: ")+review.review_id,
    "SHA-256: "+review.review_digest,
    "",
  ];
  for (const [title,doc] of [
    [cs?"OBCHODNÍ PODMÍNKY":"TERMS OF SALE",review.terms],
    [cs?"ODSTOUPENÍ A REKLAMACE":"WITHDRAWAL AND COMPLAINTS",review.consumer_rights],
  ] as const) {
    lines.push(title,(cs?"Verze: ":"Version: ")+doc.id,"SHA-256: "+doc.sha256,
      cs?"--- ZAČÁTEK ZNĚNÍ ---":"--- START OF DOCUMENT ---",
      doc.content,cs?"--- KONEC ZNĚNÍ ---":"--- END OF DOCUMENT ---","");
  }
  lines.push(cs?"Kopie vychází z původního záznamu, nikoli z právě platných podmínek na webu.":
    "This copy uses the original record, not the terms currently displayed on the website.","");
  return lines.join("\n");
}
