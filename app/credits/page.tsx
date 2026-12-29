import { publicMetadata, seoContext } from "@/lib/seo/metadata.server";
import Link from "next/link";
import PublicHeader from "@/components/public/PublicHeader";
import { getCookieLocale } from "@/lib/i18n/server";
import { MEMBERSHIP_PRICEBOOK } from "@/lib/memberPricebook";
import { MANUAL_QR_PURCHASES_OPEN } from "@/lib/manualQrPayments";
import { PurchaseAvailability } from "@/components/checkout/PurchaseAvailability";

export const dynamic = "force-dynamic";


export async function generateMetadata() {
  const context = await seoContext();
  const cs = context.locale==="cs";
  return publicMetadata({...context,path:"/credits",title:cs?"AT kredity":"AT Credits",description:cs?"Čtení, členství a podpora knihovny ARTales.":"Reading, membership and support for the ARTales library."});
}

export default async function CreditsInfoPage() {
  const locale = await getCookieLocale();
  const cs = locale === "cs";
  const { products, patronage } = MEMBERSHIP_PRICEBOOK;
  return (
    <div className="artales-public-shell">
      <PublicHeader active="credits" />
      <main className="artales-public-main artales-commerce" lang={locale}>
        <header className="artales-commerce-heading">
          <div>
            <h1>{cs ? "AT kredity" : "AT Credits"}</h1>
            <p>{cs ? "Jedna čtenářská peněženka. Vyber si knihy, odemykej tituly do své knihovny a čti vlastním tempem." : "One reader wallet. Choose books, unlock titles in your library and read at your own pace."}</p>
            <div className="artales-commerce-actions">
              <Link className="artales-button" href={MANUAL_QR_PURCHASES_OPEN ? "/checkout/credits" : "/gallery"}>{MANUAL_QR_PURCHASES_OPEN ? (cs ? "Dobít AT kredity" : "Top up AT Credits") : (cs ? "Procházet knihy" : "Browse books")}</Link>
              <Link className="artales-button-secondary" href="/account/credits">{cs ? "Můj kredit" : "My credit"}</Link>
            </div>
          </div>
          <div className="artales-commerce-price">
            <span>{cs ? "Trvalé online odemčení" : "Permanent online unlock"}</span>
            <strong>{products.online_unlock.standardAt} AT</strong>
            <p>{cs ? "Jeden titul v tvé knihovně." : "One title in your library."}</p>
          </div>
        </header>
        <PurchaseAvailability locale={locale} open={MANUAL_QR_PURCHASES_OPEN} />
        <div className="artales-commerce-grid">
          <article className="artales-commerce-card">
            <h2>{cs ? "Vlastní knihovna" : "Your own library"}</h2>
            <p>{cs ? "Trvale odemčený titul zůstává u tvého účtu. Vracej se k němu bez dalšího odemykání." : "A permanently unlocked title stays with your account. Come back to it without unlocking it again."}</p>
            <Link href="/gallery">{cs ? "Objev knihy" : "Discover books"}</Link>
          </article>
          <article className="artales-commerce-card">
            <h2>{cs ? "Členství podle tvého tempa" : "Membership at your pace"}</h2>
            <p>{cs ? "Členství za AT nabízí další čtenářské možnosti po dobu platnosti. Neobnovuje se automaticky." : "Membership paid in AT offers additional reading options for its active period. It does not renew automatically."}</p>
            <Link href="/account/membership">{cs ? "Prohlédnout členství" : "Explore membership"}</Link>
          </article>
          <article className="artales-commerce-card">
            <h2>{cs ? "Podpora literatury" : "Support literature"}</h2>
            <p>{cs ? "Dostupný kredit můžeš věnovat na rozvoj ARTales. Dobrovolná podpora se sčítá." : "You can gift available credit to help develop ARTales. Voluntary contributions add up."}</p>
            <Link href="/account/credits#support">{cs ? "Podpořit z kreditu" : "Support from credit"}</Link>
          </article>
        </div>
        <div className="artales-commerce-grid artales-commerce-grid--two">
          <section className="artales-commerce-card">
            <h2>{cs ? "Další podoby knih" : "Other book formats"}</h2>
            <p>{cs ? "PDF a EPUB edice připravujeme. Až budou u konkrétního díla dostupné, jeho trvalé online odemčení přinese zvýhodněnou cenu." : "PDF and EPUB editions are in preparation. Once available for a particular title, a permanent online unlock will give you a reduced edition price."}</p>
            <dl className="artales-commerce-data">
              <div><dt>PDF / EPUB</dt><dd>{products.pdf_download.standardAt} AT · {products.pdf_download.ownedOnlineAt} AT {cs ? "po odemčení" : "after unlock"}</dd></div>
              <div><dt>PDF + EPUB</dt><dd>{products.pdf_epub_bundle.standardAt} AT · {products.pdf_epub_bundle.ownedOnlineAt} AT {cs ? "po odemčení" : "after unlock"}</dd></div>
            </dl>
          </section>
          <section className="artales-commerce-card">
            <h2>{cs ? "Patronství" : "Patronage"}</h2>
            <dl className="artales-commerce-data">
              <div><dt>{cs ? "Patron ARTales" : "ARTales Patron"}</dt><dd>{patronage.patronAt} AT</dd></div>
              <div><dt>{cs ? "Mecenáš ARTales" : "ARTales Benefactor"}</dt><dd>{patronage.mecenatAt} AT</dd></div>
            </dl>
            <p>{cs ? "Hranice celkové podpory, nikoli ceny členství. Veřejná viditelnost v Síni ARTales je dobrovolná." : "Total support thresholds, not membership prices. Public visibility in the ARTales Hall is voluntary."}</p>
            <Link href="/hall">{cs ? "Síň ARTales" : "ARTales Hall"}</Link>
          </section>
        </div>
        <footer className="artales-commerce-footer">
          <Link href="/legal/purchases">{cs ? "Platby, doklady a reklamace" : "Payments, receipts and complaints"}</Link>
          <Link href="/legal/contact">{cs ? "Kontakt a pomoc" : "Contact and help"}</Link>
        </footer>
      </main>
    </div>
  );
}
