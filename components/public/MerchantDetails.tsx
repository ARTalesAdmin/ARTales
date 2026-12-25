import type { SupportedLocale } from "@/lib/i18n/config";
import { activeMerchantProfile as merchant } from "@/lib/merchantProfile";

export default function MerchantDetails({
  locale,
  role,
}: {
  locale: SupportedLocale;
  role: "operator" | "seller" | "controller";
}) {
  const cs = locale === "cs";
  const headings = {
    operator: cs ? "Provozovatel ARTales" : "ARTales operator",
    seller: cs ? "Prodávající" : "Seller",
    controller: cs ? "Správce osobních údajů" : "Data controller",
  };
  return (
    <section className="artales-info-note" aria-label={headings[role]}>
      <h2>{headings[role]}</h2>
      <p>
        <strong>{merchant.legalName}</strong> ·{" "}
        {merchant.legalForm === "sole-trader"
          ? cs
            ? "OSVČ"
            : "sole trader"
          : cs
            ? "obchodní společnost"
            : "company"}
        <br />
        {cs ? "IČO" : "Business ID (IČO)"}: {merchant.registrationNumber}
        <br />
        {merchant.street}, {merchant.postalCode} {merchant.city},{" "}
        {cs ? "Česko" : "Czechia"}
      </p>
      <p>
        <a href={`mailto:${merchant.email}`}>{merchant.email}</a>
        <br />
        <a href={`tel:${merchant.phone.replace(/\s/g, "")}`}>
          {merchant.phone}
        </a>
      </p>
    </section>
  );
}
