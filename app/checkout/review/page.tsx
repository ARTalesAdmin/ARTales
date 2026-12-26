import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import PublicHeader from "@/components/public/PublicHeader";
import SubmitOnceButton from "@/components/checkout/SubmitOnceButton";
import { requireCompletedAccountProfile } from "@/lib/account";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { isQrOrderId } from "@/lib/manualQrEconomicContract";
import { getManualQrCountries, MANUAL_QR_PURCHASES_OPEN } from "@/lib/manualQrPayments";
import { readQrContractReview } from "@/lib/qrContractCheckoutServer";
import { confirmReviewedQrOrder } from "./actions";

export const dynamic = "force-dynamic";
export const metadata = { title:"Checkout review · ARTales",robots:{index:false,follow:false} };

type Props = { searchParams?: Promise<{review?:string;error?:string}> };

export default async function CheckoutReviewPage({searchParams}:Props) {
  if (!MANUAL_QR_PURCHASES_OPEN) redirect("/checkout/credits");
  const params=(await searchParams)??{};
  if (!isQrOrderId(params.review)) notFound();
  const reviewPath=`/checkout/review?review=${encodeURIComponent(params.review)}`;
  const profile=await requireCompletedAccountProfile(reviewPath);
  const locale=resolveProfileLocale(profile,await getCookieLocale());
  const read=await readQrContractReview(params.review);
  if (read.ok && read.stage==="confirmed") redirect(`/checkout/qr?order=${encodeURIComponent(read.orderId)}`);
  if (!read.ok) {
    if (read.reason==="review_unavailable") notFound();
    const cs=locale==="cs";
    const stale=read.reason==="stale_review";
    return <div className="artales-public-shell"><PublicHeader />
      <main className="artales-checkout-coming-soon artales-checkout-qr artales-credit-checkout" lang={locale}>
        <h1>{cs?"Rekapitulace nabídky":"Review your offer"}</h1>
        <p role="status">{stale
          ?(cs?"Nabídka vypršela nebo se změnily podmínky. Tuto nabídku již nelze potvrdit.":"The offer has expired or its terms changed. It cannot be confirmed.")
          :(cs?"Stav nabídky se nepodařilo ověřit. Nevytvářej další objednávku, dokud neověříš výsledek.":"The review status could not be verified. Do not create another order until its outcome is known.")}</p>
        <div className="artales-account-actions">
          {stale?<><Link className="artales-button-secondary" href="/checkout/credits">{cs?"Nový výběr kreditu":"Select credit again"}</Link>
            <Link className="artales-button-secondary" href="/checkout/support">{cs?"Nový výběr podpory":"Select support again"}</Link></>
            :<Link className="artales-button-secondary" href={reviewPath}>{cs?"Znovu ověřit stav":"Check status again"}</Link>}
          <Link className="artales-button-secondary" href="/legal/contact">{cs?"Kontaktovat ARTales":"Contact ARTales"}</Link>
        </div>
      </main></div>;
  }
  const {review}=read;
  // Keep the entire contractual review in its originally prepared language,
  // even if the profile's locale changes in another tab.
  const cs=review.locale==="cs", offer=review.offer, merchant=review.merchant;
  const country=getManualQrCountries(review.locale).find(c=>c.code===offer.country)?.label??offer.country;
  const back=offer.kind==="credit_topup"?"/checkout/credits":"/checkout/support";
  const unresolved=["unknown_result","reconciliation_required","historical_evidence_unavailable","request_conflict"].includes(params.error??"");
  const needsFresh=params.error==="stale_review";
  const canConfirm=!needsFresh; // Expiry is checked by the authoritative read and confirm RPCs.
  const notice=params.error==="invalid_confirmation"
    ?(cs?"Potvrď obchodní podmínky a použij závazné tlačítko objednávky.":"Accept the terms and use the binding order button.")
    :needsFresh?(cs?"Cena nebo nabídka se změnila. Je potřeba nový výběr.":"The price or offer changed. A new review is required.")
    :unresolved?(cs?"Výsledek posledního potvrzení není jistý. Pokud ji potvrdíš znovu, nevytvoří se duplicitní objednávka.":"The previous confirmation outcome is uncertain. Confirming this review again will not create a duplicate order.")
    :params.error?(cs?"Objednávku se nepodařilo potvrdit. Zkontroluj nabídku nebo nás kontaktuj.":"The order could not be confirmed. Review the offer or contact us."):null;
  const amount=new Intl.NumberFormat(cs?"cs-CZ":"en-GB",{style:"currency",currency:offer.currency}).format(offer.amount_cents/100);
  return <div className="artales-public-shell">
    <PublicHeader />
    <main className="artales-checkout-coming-soon artales-checkout-qr artales-credit-checkout" lang={review.locale}>
      <p className="artales-product-panel__eyebrow">{cs?"Nezávazná rekapitulace":"Non-binding review"}</p>
      <h1>{cs?"Zkontroluj svou objednávku":"Review your order"}</h1>
      <p>{cs?"Závaznou objednávku odešleš až tlačítkem níže. Zatím nic neplať.":"You place a binding order only using the button below. Do not pay yet."}</p>
      {notice&&<p role="alert" className="artales-account-notice artales-account-notice--error">{notice}</p>}
      <section className="artales-account-panel">
        <h2>{offer.title}</h2>
        <dl className="artales-commerce-data">
          <div><dt>{cs?"Celkem k úhradě":"Total payable"}</dt><dd><strong>{amount}</strong></dd></div>
          <div><dt>{cs?"Množství":"Quantity"}</dt><dd>1</dd></div>
          {offer.kind==="credit_topup"&&<div><dt>{cs?"Připsané kredity":"Credits to receive"}</dt><dd>{offer.credit_amount} AT</dd></div>}
          <div><dt>{cs?"Země zákazníka":"Customer country"}</dt><dd>{country}</dd></div>
          <div><dt>{cs?"Způsob platby":"Payment method"}</dt><dd>{offer.rail==="cz_domestic_qr"?"QR / CZK":"SEPA QR / EUR"}</dd></div>
          <div><dt>{cs?"Platnost nabídky do":"Offer valid until"}</dt><dd><time dateTime={review.expires_at}>{new Intl.DateTimeFormat(cs?"cs-CZ":"en-GB",{dateStyle:"medium",timeStyle:"short",timeZone:"Europe/Prague"}).format(new Date(review.expires_at))} ({cs?"pražský čas":"Prague time"})</time></dd></div>
        </dl>
        <p>{offer.kind==="credit_topup"
          ?(cs?"Jde o jednorázové dobití AT, nikoliv předplatné. Kredit se připisuje po ověření platby.":"This is a one-time AT top-up, not a subscription. Credit is assigned after payment verification.")
          :(cs?"Jednorázová dobrovolná podpora. Nezískáváš knihu, členství ani AT kredity; příspěvek se eviduje v rámci patronství.":"One-time voluntary support. You do not receive a book, membership or AT Credits; the contribution is recorded toward patronage.")}</p>
      </section>
      <section className="artales-account-panel">
        <h2>{cs?"Prodávající":"Seller"}</h2>
        <p>{merchant.legalName} · {merchant.brand} ({merchant.legalForm==="sole-trader"?(cs?"OSVČ":"sole trader"):(cs?"společnost":"company")})</p>
        <p>{cs?"IČO":"Business ID"}: {merchant.registrationNumber}<br/>{merchant.street}, {merchant.postalCode} {merchant.city}, {merchant.countryCode}</p>
        <p>{merchant.email} · {merchant.phone}</p>
      </section>
      <section className="artales-account-panel">
        <h2>{cs?"Smluvní dokumenty":"Contract documents"}</h2>
        <p>{cs?"Níže jsou konkrétní znění platná pro tuto nabídku. Informace o odstoupení a reklamacích jsou její součástí.":"These are the exact versions applicable to this offer. Withdrawal and complaints information forms part of the offer."}</p>
        {[{title:cs?"Obchodní podmínky":"Terms of sale",doc:review.terms},
          {title:cs?"Odstoupení a reklamace":"Withdrawal and complaints",doc:review.consumer_rights}].map(({title,doc})=><details key={doc.id} style={{marginBlock:"1rem"}}>
            <summary><strong>{title}</strong></summary>
            <p className="artales-member-muted">{cs?"Verze":"Version"}: {doc.id}</p>
            <div style={{whiteSpace:"pre-wrap",overflowWrap:"anywhere",lineHeight:1.55}}>{doc.content}</div>
          </details>)}
        <p>{cs?"Toto potvrzení nezahrnuje žádost o okamžité plnění ani vzdání se práva na odstoupení.":"This confirmation does not include an early-supply request or waiver of your withdrawal rights."}</p>
        {canConfirm&&<form action={confirmReviewedQrOrder} className="artales-credit-package-card__form">
          <input type="hidden" name="review_id" value={review.review_id}/>
          <input type="hidden" name="review_digest" value={review.review_digest}/>
          <label style={{display:"flex",alignItems:"flex-start",gap:"0.6rem",marginBlock:"1rem"}}>
            <input type="checkbox" name="terms_accepted" value="yes" required/>
            <span>{review.terms_action_text}</span>
          </label>
          <p><strong>{offer.title} · {amount}</strong></p>
          <p>{cs?"Jednorázová platba, bez automatického obnovení.":"One-time payment, no automatic renewal."}</p>
          <SubmitOnceButton name="binding_action" value="confirm">{review.binding_action_text}</SubmitOnceButton>
        </form>}
        {!canConfirm&&<p role="status">{cs?"Platnost nabídky skončila nebo se její údaje změnily. Nejdřív ověř stav původní objednávky.":"The review expired or its details changed. Check the original order status first."}</p>}
      </section>
      <div className="artales-account-actions">
        {unresolved?<Link className="artales-button-secondary" href={reviewPath}>{cs?"Ověřit stav této nabídky":"Check this review again"}</Link>
          :<Link className="artales-button-secondary" href={back}>{cs?"Změnit výběr":"Change selection"}</Link>}
        <Link className="artales-button-secondary" href="/legal/contact">{cs?"Kontaktovat ARTales":"Contact ARTales"}</Link>
      </div>
    </main>
  </div>;
}

