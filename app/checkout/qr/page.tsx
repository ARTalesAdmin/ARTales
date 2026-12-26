import { WITHDRAWAL_WEB_OPEN } from "@/lib/withdrawalContract";
import {listOwnQrIssuedDocuments} from "@/lib/qrIssuedDocumentsServer";
import QrIssuedDocumentLinks from "@/components/checkout/QrIssuedDocumentLinks";
import Image from "next/image";
import Link from "next/link";
import { purchaseContactHref } from "@/lib/purchaseContact";
import { notFound } from "next/navigation";
import PublicHeader from "@/components/public/PublicHeader";
import { requireCompletedAccountProfile } from "@/lib/account";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import {
  formatManualPaymentAmount,
  getManualQrOrderSummary,
  getManualQrPaymentConfig,
  MANUAL_QR_PURCHASES_OPEN,
} from "@/lib/manualQrPayments";
import { cancelManualQrOrderAction } from "./actions";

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
    qrMissingText: "QR kód nyní není dostupný. Pokud si nejsi jistý/á platebními údaji, kontaktuj nás před platbou.",
    configMissing: "Platební údaje nyní nejsou úplné. Nic neplať a kontaktuj ARTales.",
    manualCheck: "Ruční kontrola",
    cancelled: "Platební pokyn byl zrušený. Pokud jsi už zaplatil/a, napiš nám prosím přes podporu.",
    alreadyClosed: "Tento platební pokyn už není aktivní.",
    sentPayment: "Potřebuji pomoc s platbou",
    cancelPayment: "Rozmyslel/a jsem si to",
    contactSupport: "Napsat podpoře",
    backToCredit: "Zpět na dobití kreditu",
    whatNext: "Co se stane po platbě?",
    supportNext:
      "Podporu po přijetí a ručním ověření platby v bance zaevidujeme jako příspěvek projektu ARTales. Nejde o nákup konkrétního titulu, ale o podporu ediční práce, čtečky a dalšího rozvoje.",
    creditNext:
      "Po přijetí a ručním ověření platby v bance připíšeme kredit na tvůj účet. Zůstatek i historii najdeš v části Kredit. Platbu nám nemusíš oznamovat.",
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
    qrMissingText: "The QR code is unavailable. If you are unsure about the payment details, contact us before paying.",
    configMissing: "Payment details are incomplete. Do not pay; contact ARTales.",
    manualCheck: "Manual check",
    cancelled: "This payment instruction has been cancelled. If you already paid, please contact support.",
    alreadyClosed: "This payment instruction is no longer active.",
    sentPayment: "I need help with this payment",
    cancelPayment: "I changed my mind",
    contactSupport: "Contact support",
    backToCredit: "Back to credit top-up",
    whatNext: "What happens after payment?",
    supportNext:
      "Once we receive and manually verify your payment in the bank, we record it as a contribution to ARTales. It is not a purchase of a specific title; it supports editorial work, the reader, and platform development.",
    creditNext:
      "Once we receive and manually verify your payment in the bank, we will credit your account. You can find your balance and history in the Credit section. You do not need to notify us about your payment.",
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

  const [order, config, documents] = await Promise.all([
    getManualQrOrderSummary(profile.id, params.order),
    Promise.resolve(getManualQrPaymentConfig(locale)),
    listOwnQrIssuedDocuments(),
  ]);

  if (!order) notFound();

  const isCancelled = order.status === "cancelled" || order.status === "refunded" || Boolean(order.userCancelledAt || order.manualCancelledAt);
  const isClosed = isCancelled || order.status !== "pending_payment" || order.paymentStatus !== "pending" ||
    !["not_ready","pending","manual_required"].includes(order.item?.fulfillmentStatus ?? "");
  const canPay = MANUAL_QR_PURCHASES_OPEN && !isClosed;
  const successNotice = params.success === "cancelled" ? t.cancelled : null;
  const errorNotice = params.error === "unknown_result"
    ? (locale === "cs" ? "Výsledek zrušení není ověřen. Zkontroluj stav objednávky, případně kontaktuj podporu." : "Cancellation outcome is unconfirmed. Check the order status or contact support.")
    : params.error ? t.alreadyClosed : null;

  return (
    <div className="artales-public-shell">
      <PublicHeader active="credits" />
      <main className="artales-checkout-coming-soon artales-checkout-qr" lang={locale}>
        <p className="artales-product-panel__eyebrow">{t.eyebrow}</p>
        <h1>{isClosed ? t.alreadyClosed : canPay ? t.title : (locale === "cs" ? "QR platby jsou dočasně pozastavené" : "QR payments are temporarily paused")}</h1>
        {canPay ? <p>{t.intro}</p> : !isClosed ? <p role="status">{locale === "cs" ? "Novou platbu nyní neposílej. Údaje objednávky zůstávají dostupné pro kontrolu a případný dotaz." : "Do not send a new payment right now. Order details remain available for your records and any enquiry."}</p> : null}

        {successNotice ? <div className="artales-account-notice artales-account-notice--success">{successNotice}</div> : null}
        {errorNotice ? <div className="artales-account-notice artales-account-notice--error">{errorNotice}</div> : null}
        {isCancelled ? <div className="artales-account-notice artales-account-notice--error">{t.cancelled}</div> : null}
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

        {canPay ? <section className="artales-account-panel artales-qr-payment-panel">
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

        {canPay && !config.isConfigured ? (
          <div className="artales-account-notice artales-account-notice--error">
            {t.configMissing}
          </div>
        ) : null}

        <section className="artales-account-panel">
          <p className="artales-account-card__label">{t.manualCheck}</p>
          <h2>{t.whatNext}</h2>
          {order.kind === "support" ? <p>{t.supportNext}</p> : <p>{t.creditNext}</p>}
          <QrIssuedDocumentLinks orderId={order.id} kinds={documents?.[order.id]} locale={locale}/>
          {WITHDRAWAL_WEB_OPEN && <Link className="artales-button-secondary" href={`/legal/withdrawal?order=${encodeURIComponent(order.id)}`}>{locale === "cs" ? "Odstoupit od smlouvy" : "Withdraw from a contract"}</Link>}
        </section>

        <div className="artales-account-actions artales-qr-payment-actions">
          {!isClosed ? (
            <form action={cancelManualQrOrderAction}>
              <input type="hidden" name="order_id" value={order.id} />
              <button className="artales-button-secondary" type="submit">{t.cancelPayment}</button>
            </form>
          ) : null}
          <a className="artales-button" href={purchaseContactHref(order.id, locale)}>{t.contactSupport}</a>
          <Link className="artales-button-secondary" href="/legal/purchases">{locale === "cs" ? "Nákupy a reklamace" : "Purchases and complaints"}</Link>
          <Link className="artales-button-secondary" href="/account/credits">{locale === "cs" ? "Moje platby a kredit" : "My payments and credit"}</Link>
          <Link className="artales-button-secondary" href="/account/library">{t.library}</Link>
          {MANUAL_QR_PURCHASES_OPEN && <Link className="artales-button-secondary" href="/checkout/support">{t.support}</Link>}
        </div>
      </main>
    </div>
  );
}
