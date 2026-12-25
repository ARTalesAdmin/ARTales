import { randomUUID } from "crypto";
import { qrRetrySelection } from "@/lib/manualQrEconomicContract";
import Link from "next/link";
import PublicHeader from "@/components/public/PublicHeader";
import { requireCompletedAccountProfile } from "@/lib/account";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import {
  CREDIT_TOPUP_PACKAGES,
  getManualQrCountries,
  MANUAL_QR_PURCHASES_OPEN,
} from "@/lib/manualQrPayments";
import SubmitOnceButton from "@/components/checkout/SubmitOnceButton";
import { createCreditTopupOrder } from "./actions";

export const dynamic = "force-dynamic";

type PageProps = {
  searchParams?: Promise<{ error?: string; retry?: string; package?: string; country?: string }>;
};

const copy = {
  cs: {
    eyebrow: "Čtenářský kredit",
    title: "Dobít kredit ARTales",
    intro:
      "Dobij si AT kredity do čtenářské peněženky a používej je postupně pro online čtení, ediční soubory, členství i podporu ARTales. Produkty a členství se pak platí přehledně ze zůstatku účtu.",
    launchLabel: "Platební cesta",
    launchTitle: "QR převod jako dostupná alternativa",
    launchText:
      "Dobití teď probíhá přes QR / bankovní převod. Platební bránu připravíme později jako pohodlnější způsob dobíjení, ale princip zůstane stejný: nejdřív AT peněženka, potom čtení a edice.",
    country: "Země zákazníka",
    submit: "Zkontrolovat nabídku",
    submitPending: "Připravuji rekapitulaci…",
    support: "Chci raději podpořit ARTales",
    library: "Moje knihovna",
    credits: "kreditů",
    priceNote: "Částka se podle země připraví na další stránce jako QR / převodní pokyn.",
    errors: {
      invalid_package: "Vybraný balíček kreditu se nepodařilo načíst.",
      unsupported_country: "QR platby jsou teď dostupné pro podporované země v rámci EHP.",
      fallback: "Nabídku se nepodařilo připravit. Zkus to prosím znovu, nebo nás kontaktuj.",
    },
  },
  en: {
    eyebrow: "Reader credit",
    title: "Top up ARTales credit",
    intro:
      "Top up AT Credits into the reader wallet and use them gradually for online reading, editions, membership and ARTales support. Products and membership are then paid clearly from the account balance.",
    launchLabel: "Payment path",
    launchTitle: "QR transfer as an available alternative",
    launchText:
      "Top-up currently uses QR / bank transfer. A payment gateway can later become the more convenient top-up method, but the principle remains the same: AT wallet first, then reading and editions.",
    country: "Customer country",
    submit: "Review offer",
    submitPending: "Preparing review…",
    support: "I would rather support ARTales",
    library: "My library",
    credits: "credits",
    priceNote: "The amount is prepared on the next page as a QR / transfer instruction based on country.",
    errors: {
      invalid_package: "The selected credit package could not be loaded.",
      unsupported_country: "QR payments are currently available for supported countries within the EEA.",
      fallback: "The offer could not be prepared. Please try again or contact us.",
    },
  },
} as const;

function getCheckoutError(error: string | undefined, locale: "cs" | "en") {
  const t = copy[locale].errors;
  switch (error) {
    case "invalid_package":
      return t.invalid_package;
    case "unsupported_country":
      return t.unsupported_country;
    case "intent_failed":
    case "order_failed":
    case "item_failed":
      return t.fallback;
    case "documents_unavailable":
    case "payment_unavailable":
      return locale === "cs" ? "Nabídka zatím není dostupná. Nic neplať." : "This offer is not available yet. Do not pay.";
    case "request_conflict":
    case "historical_evidence_unavailable":
    case "reconciliation_required":
      return locale === "cs" ? "Původní objednávku je potřeba nejdřív ověřit. Nevytvářej druhou a nic neplať navíc." : "Check the original order first. Do not start a second order or make an additional payment.";
    case "unknown_result":
      return locale === "cs" ? "Stav nabídky se nepodařilo ověřit. Zopakuj stejný balíček a zemi, případně nás kontaktuj." : "The review status could not be verified. Retry the same package and country, or contact us.";
    default:
      return error ? t.fallback : null;
  }
}

export default async function CreditTopupPage({ searchParams }: PageProps) {
  const [profile, cookieLocale] = await Promise.all([
    requireCompletedAccountProfile("/checkout/credits"),
    getCookieLocale(),
  ]);
  const locale = resolveProfileLocale(profile, cookieLocale);
  const t = copy[locale];
  if (!MANUAL_QR_PURCHASES_OPEN) {
    return (
      <div className="artales-public-shell">
        <PublicHeader active="gallery" />
        <main className="artales-checkout-coming-soon artales-checkout-qr artales-credit-checkout">
          <p className="artales-product-panel__eyebrow">{t.eyebrow}</p>
          <h1>{t.title}</h1>
          <p role="status">{locale === "cs" ? "Nové QR platby jsou dočasně pozastavené. Stávající kredit a knihovna zůstávají dostupné." : "New QR payments are temporarily paused. Your existing credit and library remain available."}</p>
          <div className="artales-account-actions">
            <Link className="artales-button-secondary" href="/account/credits">{locale === "cs" ? "Můj kredit" : "My credit"}</Link>
            <Link className="artales-button-secondary" href="/account/library">{t.library}</Link>
          </div>
        </main>
      </div>
    );
  }
  const countries = getManualQrCountries(locale);
  const params = (await searchParams) ?? {};
  const error = getCheckoutError(params.error, locale);
  const retrySelection = params.error === "unknown_result" ? qrRetrySelection(params) : null;
  const retry = retrySelection && CREDIT_TOPUP_PACKAGES.some(p=>p.code===retrySelection.packageCode) && countries.some(c=>c.code===retrySelection.country) ? retrySelection : null;
  const needsReconciliation = ["request_conflict","historical_evidence_unavailable","reconciliation_required"].includes(params.error??"") || (params.error==="unknown_result" && !retry);
  const availablePackages = needsReconciliation ? [] : retry ? CREDIT_TOPUP_PACKAGES.filter(p=>p.code===retry.packageCode) : CREDIT_TOPUP_PACKAGES;

  return (
    <div className="artales-public-shell">
      <PublicHeader active="gallery" />
      <main className="artales-checkout-coming-soon artales-checkout-qr artales-credit-checkout">
        <p className="artales-product-panel__eyebrow">{t.eyebrow}</p>
        <h1>{t.title}</h1>
        <p>{t.intro}</p>

        {error ? <div className="artales-account-notice artales-account-notice--error">{error}</div> : null}

        <section className="artales-account-panel artales-qr-eu-note">
          <p className="artales-account-card__label">{t.launchLabel}</p>
          <h2>{t.launchTitle}</h2>
          <p>{t.launchText}</p>
        </section>

        {needsReconciliation && <div className="artales-account-actions">
          <Link className="artales-button-secondary" href="/account/credits">{locale === "cs" ? "Moje platby" : "My payments"}</Link>
          <Link className="artales-button-secondary" href="/legal/contact">{locale === "cs" ? "Kontaktovat ARTales" : "Contact ARTales"}</Link>
        </div>}
        <section className="artales-credit-package-grid" aria-label={t.eyebrow}>
          {availablePackages.map((item) => (
            <article key={item.code} className="artales-credit-package-card">
              {item.badge ? <p className="artales-credit-package-card__badge">{item.badge}</p> : null}
              <p className="artales-account-card__label">{item.creditAmount} {t.credits}</p>
              <h2>{item.title}</h2>
              <p>{item.description}</p>
              <strong>{item.creditAmount} {t.credits}</strong>
              <p className="artales-member-muted">{t.priceNote}</p>
              <form action={createCreditTopupOrder} className="artales-credit-package-card__form">
                <input type="hidden" name="package_code" value={item.code} />
                <input type="hidden" name="submission_key" value={retry?.packageCode === item.code ? retry.key : `${item.code}-${randomUUID()}`} />
                {retry ? <><input type="hidden" name="billing_country" value={retry.country}/><p>{t.country}: {countries.find(c=>c.code===retry.country)?.label}</p></> : <label>
                  {t.country}
                  <select name="billing_country" defaultValue="CZ" required>
                    {countries.map((country) => (
                      <option key={country.code} value={country.code}>{country.label}</option>
                    ))}
                  </select>
                </label>}
                <SubmitOnceButton pendingLabel={t.submitPending}>{t.submit}</SubmitOnceButton>
              </form>
            </article>
          ))}
        </section>

        {!needsReconciliation && !retry && <div className="artales-account-actions">
          <Link className="artales-button-secondary" href="/credits">{locale === "cs" ? "Jak fungují AT kredity" : "How AT Credits work"}</Link>
          <Link className="artales-button-secondary" href="/checkout/support">{t.support}</Link>
          <Link className="artales-button-secondary" href="/account/library">{t.library}</Link>
        </div>}
      </main>
    </div>
  );
}

