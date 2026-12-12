import Image from "next/image";
import Link from "next/link";
import { notFound } from "next/navigation";
import PublicHeader from "@/components/public/PublicHeader";
import { requireCompletedAccountProfile } from "@/lib/account";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import {
  formatManualPaymentAmount,
  getManualQrOrderSummary,
  getManualQrPaymentConfig,
} from "@/lib/manualQrPayments";
import { cancelManualQrOrderAction } from "./actions";
import { readQrOrderAcknowledgement } from "@/lib/qrOrderAcknowledgementServer";
import { readOwnStoredQrDocument } from "@/lib/qrCommunicationStoredDocumentServer";

export const dynamic = "force-dynamic";

type PageProps = {
  searchParams?: Promise<{ order?: string; success?: string; error?: string }>;
};

const copy = {
  cs: {
    eyebrow: "QR platba",
    title: "Platební pokyn je připravený",
    intro:
      "Naskenuj QR kód v bankovní aplikaci. Částka, variabilní symbol a zpráva pro příjemce jsou součástí platebního pokynu. Jakmile platba dorazí, přiřadíme ji podle variabilního symbolu.",
    type: "Typ platby",
    amount: "Částka",
    country: "Země",
    launch: "Podporovaná platební oblast",
    vs: "Variabilní symbol",
    message: "Zpráva",
    paymentDetails: "Platební údaje",
    account: "Účet",
    iban: "IBAN",
    qrAlt: "Dynamický QR kód pro platbu ARTales",
    qrReady: "QR je vytvořený pro tuto konkrétní platbu. Přesto prosím v bance zkontroluj částku a variabilní symbol.",
    qrMissingTitle: "QR zatím nelze vygenerovat",
    qrMissingText: "Pro dynamické QR je potřeba nastavit IBAN. Do té doby použij údaje výše ručně.",
    configMissing: "Chybí platební konfigurace. Pro produkci nastav alespoň ARTALES_QR_IBAN.",
    manualCheck: "Ruční kontrola",
    paidReported: "Děkujeme. Pokud potřebuješ k platbě něco doplnit, napiš nám prosím podporu.",
    cancelled: "Platební pokyn byl zrušený. Pokud jsi už zaplatil/a, napiš nám prosím přes podporu.",
    alreadyClosed: "Tento platební pokyn už není aktivní.",
    sentPayment: "Potřebuji pomoc s platbou",
    cancelPayment: "Rozmyslel/a jsem si to",
    contactSupport: "Napsat podpoře",
    backToCredit: "Zpět na dobití kreditu",
    whatNext: "Co se stane po platbě?",
    supportNext:
      "Podporu po přijetí zaevidujeme jako příspěvek projektu ARTales. Nejde o nákup konkrétního titulu, ale o podporu ediční práce, čtečky a dalšího rozvoje.",
    creditNext:
      "Kredit po připsání platby přiřadíme k tvému účtu. Zůstatek i historii najdeš v části Kredit.",
    library: "Moje knihovna",
    moreCredit: "Dobít další kredit",
    support: "Podpořit ARTales",
    railCz: "Česká QR platba · CZK",
    railSepa: "SEPA QR platba · EUR",
    railGeneric: "QR platba",
  },
  en: {
    eyebrow: "QR payment",
    title: "Your payment instruction is ready",
    intro:
      "Scan the QR code in your banking app. The amount, variable symbol, and payment message are included in the payment instruction. Once the payment arrives, we match it by the variable symbol.",
    type: "Payment type",
    amount: "Amount",
    country: "Country",
    launch: "Supported payment area",
    vs: "Variable symbol",
    message: "Message",
    paymentDetails: "Payment details",
    account: "Account",
    iban: "IBAN",
    qrAlt: "Dynamic ARTales payment QR code",
    qrReady: "This QR code is generated for this specific payment. Please still check the amount and variable symbol in your banking app.",
    qrMissingTitle: "QR cannot be generated yet",
    qrMissingText: "Dynamic QR requires IBAN configuration. Until then, use the manual payment details above.",
    configMissing: "Payment configuration is missing. For production, set at least ARTALES_QR_IBAN.",
    manualCheck: "Manual check",
    paidReported: "Thank you. If you need to add anything to the payment, please contact support.",
    cancelled: "This payment instruction has been cancelled. If you already paid, please contact support.",
    alreadyClosed: "This payment instruction is no longer active.",
    sentPayment: "I need help with this payment",
    cancelPayment: "I changed my mind",
    contactSupport: "Contact support",
    backToCredit: "Back to credit top-up",
    whatNext: "What happens after payment?",
    supportNext:
      "After the payment arrives, we record it as a contribution to ARTales. It is not a purchase of a specific title; it supports editorial work, the reader, and platform development.",
    creditNext:
      "After the payment arrives, we assign the credit to your account. You can find the balance and history in the Credit section.",
    library: "My library",
    moreCredit: "Top up more credit",
    support: "Support ARTales",
    railCz: "Czech QR payment · CZK",
    railSepa: "SEPA QR payment · EUR",
    railGeneric: "QR payment",
  },
} as const;

function getKindLabel(kind: string, locale: "cs" | "en") {
  if (locale === "en") return kind === "support" ? "Support ARTales" : "Credit top-up";
  return kind === "support" ? "Podpora ARTales" : "Dobití kreditu";
}

function getPaymentRailLabel(paymentRail: string | null, locale: "cs" | "en") {
  const t = copy[locale];
  if (paymentRail === "cz_domestic_qr") return t.railCz;
  if (paymentRail === "sepa_qr") return t.railSepa;
  return t.railGeneric;
}

export default async function ManualQrCheckoutPage({ searchParams }: PageProps) {
  const params = (await searchParams) ?? {};
  const [profile, cookieLocale] = await Promise.all([
    requireCompletedAccountProfile(
      params.order ? `/checkout/qr?order=${encodeURIComponent(params.order)}` : "/checkout/credits"
    ),
    getCookieLocale(),
  ]);
  const locale = resolveProfileLocale(profile, cookieLocale);
  const t = copy[locale];

  if (!params.order) notFound();

  const [order, config] = await Promise.all([
    getManualQrOrderSummary(profile.id, params.order),
    Promise.resolve(getManualQrPaymentConfig(locale)),
  ]);

  if (!order) notFound();
  const [acknowledgement,sellerAcceptance,paymentReceipt]=await Promise.all([
    readQrOrderAcknowledgement(order.id),
    readOwnStoredQrDocument(order.id,"seller-acceptance"),
    readOwnStoredQrDocument(order.id,"payment-receipt"),
  ]);

  const isCancelled = order.status === "cancelled" || order.status === "refunded" || Boolean(order.userCancelledAt || order.manualCancelledAt);
  const isClosed = isCancelled || order.status !== "pending_payment" || order.paymentStatus !== "pending" ||
    !["not_ready","pending","manual_required"].includes(order.item?.fulfillmentStatus ?? "");
  const successNotice = params.success === "cancelled" ? t.cancelled : null;
  const errorNotice = params.error === "unknown_result"
    ? (locale === "cs" ? "Výsledek zrušení není ověřen. Zkontroluj stav objednávky, případně kontaktuj podporu." : "Cancellation outcome is unconfirmed. Check the order status or contact support.")
    : params.error ? t.alreadyClosed : null;

  return (
    <div className="artales-public-shell">
      <PublicHeader active="gallery" />
      <main className="artales-checkout-coming-soon artales-checkout-qr">
        <p className="artales-product-panel__eyebrow">{t.eyebrow}</p>
        <h1>{isClosed ? t.alreadyClosed : t.title}</h1>
        {!isClosed ? <p>{t.intro}</p> : null}

        {successNotice ? <div className="artales-account-notice artales-account-notice--success">{successNotice}</div> : null}
        {errorNotice ? <div className="artales-account-notice artales-account-notice--error">{errorNotice}</div> : null}
        {isCancelled ? <div className="artales-account-notice artales-account-notice--error">{t.alreadyClosed}</div> : null}
        <section className="artales-qr-payment-grid">
          <article className="artales-qr-payment-card artales-qr-payment-card--highlight">
            <p className="artales-account-card__label">{t.type}</p>
            <strong>{getKindLabel(order.kind, locale)}</strong>
            <span>{order.item?.title ?? "ARTales"}</span>
          </article>

          <article className="artales-qr-payment-card">
            <p className="artales-account-card__label">{t.amount}</p>
            <strong>{formatManualPaymentAmount(order.totalAmountCents, order.currency)}</strong>
            <span>{order.billingCountry ? `${t.country}: ${order.billingCountry}` : t.launch}</span>
          </article>

          <article className="artales-qr-payment-card">
            <p className="artales-account-card__label">{getPaymentRailLabel(order.paymentRail, locale)}</p>
            <strong>{order.variableSymbol}</strong>
            <span>{t.message}: {order.paymentMessage}</span>
          </article>
        </section>

        <section className="artales-account-panel">
          <h2>{locale==="cs"?"Dokumenty k objednávce":"Order documents"}</h2>
          {acknowledgement.ok ? <>
            <p>{locale==="cs"?"Uložte si potvrzení doručení objednávky včetně přesného znění tehdejších smluvních dokumentů. Nejde o potvrzení platby ani o potvrzení uzavření smlouvy.":"Save the order receipt acknowledgement including the exact contract documents for the order. It is not proof of payment or confirmation of contract conclusion."}</p>
            <a className="artales-button-secondary" href={`/api/payments/qr/${encodeURIComponent(order.id)}/acknowledgement`} download>
              {locale==="cs"?"Stáhnout potvrzení objednávky (TXT)":"Download order acknowledgement (TXT)"}
            </a>
          </> : acknowledgement.reason==="historical_evidence_unavailable" ?
            <p>{locale==="cs"?"Pro tuto starší objednávku není doloženo přesné znění potvrzené nabídky. Pokud potřebujete další podklady, kontaktujte nás.":"The exact confirmed offer is not recorded for this historical order. Contact us if you need additional records."}</p>
          : <p>{locale==="cs"?"Potvrzení objednávky nyní nelze načíst. Zkuste to znovu nebo kontaktujte ARTales.":"The order acknowledgement is currently unavailable. Try again or contact ARTales."}</p>}
          {sellerAcceptance.ok ? <>
            <p>{locale==="cs"?"Uložená kopie potvrzení přijetí objednávky obsahuje i původní nabídku a její dokumentaci.":"The stored seller acceptance includes the original offer and its documents."}</p>
            <a className="artales-button-secondary" href={`/api/payments/qr/${encodeURIComponent(order.id)}/documents/seller-acceptance`} download>
              {locale==="cs"?"Stáhnout potvrzení přijetí (TXT)":"Download seller acceptance (TXT)"}
            </a>
            <a className="artales-button-secondary" href={`/api/payments/qr/${encodeURIComponent(order.id)}/documents/seller-acceptance?format=print`} target="_blank" rel="noopener noreferrer">
              {locale==="cs"?"Tisk / uložit jako PDF":"Print / save as PDF"}
            </a>
          </> : <p>{sellerAcceptance.reason==="document_queued"
            ?(locale==="cs"?"Potvrzení přijetí objednávky se připravuje.":"Your seller acceptance document is being prepared.")
            :sellerAcceptance.reason==="communication_source_unavailable"
              ?(locale==="cs"?"Uložená kopie potvrzení přijetí není pro tuto objednávku k dispozici.":"No stored seller acceptance is available for this order.")
              :(locale==="cs"?"Potvrzení přijetí nyní nelze načíst. Zkuste to znovu nebo nás kontaktujte.":"The acceptance document is currently unavailable. Try again or contact us.")}</p>}
          {paymentReceipt.ok ? <>
            <p>{locale==="cs"?"Uložený doklad zachycuje původní ověřenou platbu a vyřízení, nikoli pozdější storno nebo vrácení peněz.":"The stored document records the original verified payment and fulfillment, not any later cancellation or refund."}</p>
            <a className="artales-button-secondary" href={`/api/payments/qr/${encodeURIComponent(order.id)}/documents/payment-receipt`} download>
              {locale==="cs"?"Stáhnout potvrzení ověřené platby (TXT)":"Download verified payment confirmation (TXT)"}
            </a>
            <a className="artales-button-secondary" href={`/api/payments/qr/${encodeURIComponent(order.id)}/documents/payment-receipt?format=print`} target="_blank" rel="noopener noreferrer">
              {locale==="cs"?"Tisk / uložit jako PDF":"Print / save as PDF"}
            </a>
          </> : <p>{paymentReceipt.reason==="document_queued"
            ?(locale==="cs"?"Doklad o ověřené platbě se připravuje.":"Your verified payment document is being prepared.")
            :paymentReceipt.reason==="communication_source_unavailable"
              ?(locale==="cs"?"Pro tuto objednávku zatím není k dispozici uložený doklad o ověřené platbě.":"No stored verified payment document is available for this order yet.")
              :(locale==="cs"?"Doklad o platbě nyní nelze načíst. Zkuste to znovu nebo nás kontaktujte.":"The payment document is currently unavailable. Try again or contact us.")}</p>}
        </section>

        {!isClosed ? <section className="artales-account-panel artales-qr-payment-panel">
          <div>
            <p className="artales-account-card__label">{t.paymentDetails}</p>
            <h2>{config.accountName}</h2>
            {config.bankName ? <p>{config.bankName}</p> : null}
            {config.accountNumber ? <p>{t.account}: <strong>{config.accountNumber}</strong></p> : null}
            {config.iban ? <p>{t.iban}: <strong>{config.iban}</strong></p> : null}
            {config.bic ? <p>BIC/SWIFT: <strong>{config.bic}</strong></p> : null}
            <p>{config.note}</p>
          </div>

          {config.isConfigured && order.qrPayload && !isCancelled ? (
            <div className="artales-qr-payment-image">
              <Image src={order.qrImageUrl} alt={t.qrAlt} width={240} height={240} unoptimized />
              <p>{t.qrReady}</p>
            </div>
          ) : (
            <div className="artales-qr-payment-image artales-qr-payment-image--empty">
              <strong>{t.qrMissingTitle}</strong>
              <p>{t.qrMissingText}</p>
            </div>
          )}
        </section> : null}

        {!isClosed && !config.isConfigured ? (
          <div className="artales-account-notice artales-account-notice--error">
            {t.configMissing}
          </div>
        ) : null}

        <section className="artales-account-panel">
          <p className="artales-account-card__label">{t.manualCheck}</p>
          <h2>{t.whatNext}</h2>
          {order.kind === "support" ? <p>{t.supportNext}</p> : <p>{t.creditNext}</p>}
        </section>

        <div className="artales-account-actions artales-qr-payment-actions">
          {!isClosed ? (
            <form action={cancelManualQrOrderAction}>
              <input type="hidden" name="order_id" value={order.id} />
              <button className="artales-button-secondary" type="submit">{t.cancelPayment}</button>
            </form>
          ) : null}
          <Link className="artales-button" href="mailto:info@artales.net">{t.contactSupport}</Link>
          <Link className="artales-button-secondary" href="/checkout/credits">{t.backToCredit}</Link>
          <Link className="artales-button-secondary" href="/account/library">{t.library}</Link>
          <Link className="artales-button-secondary" href="/checkout/support">{t.support}</Link>
        </div>
      </main>
    </div>
  );
}
