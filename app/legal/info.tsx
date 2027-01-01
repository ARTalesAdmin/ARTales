import type { ReactNode } from "react";
import Link from "next/link";
import PublicHeader from "@/components/public/PublicHeader";
import { publicMetadata, seoContext } from "@/lib/seo/metadata.server";
import type { SupportedLocale } from "@/lib/i18n/config";
import { PURCHASE_SUPPORT_EMAIL } from "@/lib/purchaseContact";

export const infoPages = {
  overview: {
    href: "/legal",
    cs: ["Informace", "Vše důležité o knihovně ARTales na jednom místě."],
    en: [
      "Information",
      "Everything you need to know about the ARTales library.",
    ],
  },
  editions: {
    href: "/legal/editions",
    cs: [
      "Naše edice",
      "Jak vybíráme, připravujeme a zpřístupňujeme literární díla.",
    ],
    en: ["Our editions", "How we select, prepare and share literary works."],
  },
  terms: {
    href: "/legal/terms",
    cs: ["Podmínky užívání", "Pravidla čtení, účtů a práce s obsahem."],
    en: ["Terms of use", "Rules for reading, accounts and using our content."],
  },
  privacy: {
    href: "/legal/privacy",
    cs: ["Ochrana soukromí", "Osobní údaje, vaše práva a nastavení analytiky."],
    en: ["Privacy", "Personal data, your rights and analytics preferences."],
  },
  purchases: {
    href: "/legal/purchases",
    cs: [
      "Platby a reklamace",
      "Doklady, přístup k nákupu, reklamace a odstoupení od smlouvy.",
    ],
    en: [
      "Payments and complaints",
      "Receipts, purchase access, complaints and withdrawal.",
    ],
  },
  contact: {
    href: "/legal/contact",
    cs: ["Kontakt", "Dotazy, podněty k edicím a pomoc s účtem."],
    en: [
      "Contact",
      "Questions, suggestions for our editions and account help.",
    ],
  },
} as const;

export type InfoKey = keyof typeof infoPages;
const keys = Object.keys(infoPages) as InfoKey[];

export async function infoMetadata(key: InfoKey) {
  const context = await seoContext();
  const [title, description] = infoPages[key][context.locale];
  return publicMetadata({...context,path:infoPages[key].href,title,description});
}

export function InfoEmail() {
  return (
    <a href={`mailto:${PURCHASE_SUPPORT_EMAIL}`}>{PURCHASE_SUPPORT_EMAIL}</a>
  );
}

export function InfoCards({ locale }: { locale: SupportedLocale }) {
  return (
    <div className="artales-info-cards">
      {keys
        .filter((key) => key !== "overview")
        .map((key) => {
          const item = infoPages[key];
          return (
            <Link className="artales-info-card" href={item.href} key={key}>
              <h2>{item[locale][0]}</h2>
              <p>{item[locale][1]}</p>
              <span aria-hidden="true" className="artales-info-arrow">
                →
              </span>
            </Link>
          );
        })}
    </div>
  );
}

export function InfoPage({
  locale,
  current,
  children,
}: {
  locale: SupportedLocale;
  current: InfoKey;
  children: ReactNode;
}) {
  const [title, description] = infoPages[current][locale];
  const cs = locale === "cs";
  return (
    <div className="artales-public-shell">
      <PublicHeader active="legal" />
      <main className="artales-public-main artales-info-main" lang={locale}>
        <header className="artales-info-heading">
          {current !== "overview" && (
            <Link className="artales-info-back" href="/legal">
              {cs ? "← Informace" : "← Information"}
            </Link>
          )}
          <h1>{title}</h1>
          <p>{description}</p>
        </header>
        {current === "overview" ? (
          children
        ) : (
          <div className="artales-info-layout">
            <nav
              className="artales-info-nav"
              aria-label={cs ? "Informační stránky" : "Information pages"}
            >
              {keys
                .filter((key) => key !== "overview")
                .map((key) => (
                  <Link
                    href={infoPages[key].href}
                    key={key}
                    aria-current={current === key ? "page" : undefined}
                  >
                    {infoPages[key][locale][0]}
                  </Link>
                ))}
            </nav>
            <article className="artales-info-article">{children}</article>
          </div>
        )}
      </main>
    </div>
  );
}
