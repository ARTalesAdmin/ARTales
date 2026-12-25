import Link from "next/link";
import PublicHeader from "@/components/public/PublicHeader";
import { getCookieLocale } from "@/lib/i18n/server";
import { PURCHASE_SUPPORT_EMAIL, withdrawalNoticeHref } from "@/lib/purchaseContact";

export const dynamic = "force-dynamic";
export const metadata = { title: "Purchases and complaints · ARTales" };

export default async function PurchaseHelpPage() {
  const locale = await getCookieLocale();
  const isCs = locale === "cs";
  const withdrawalHref = withdrawalNoticeHref(locale);
  return (
    <div className="artales-public-shell">
      <PublicHeader active="legal" />
      <main className="artales-public-main artales-legal-main">
        <p className="artales-legal-back">
          <Link href="/legal">{isCs ? "← Zpět na informace" : "← Back to information"}</Link>
        </p>
        <article className="artales-legal-article">
          <p className="artales-public-kicker">ARTales</p>
          <h1>{isCs ? "Nákupy, doklady a reklamace" : "Purchases, receipts and complaints"}</h1>
          {isCs ? (
            <>
              <h2>Platba a historie</h2>
              <p>
                V části <Link href="/account/credits">Kredit</Link> najdete historii QR objednávek a pohybů
                AT. QR platby kontrolujeme ručně. Pokud už jste platili a stav neodpovídá, neopakujte platbu
                bez prověření. Použijte odkaz na dotaz u objednávky nebo nám napište její ID.
              </p>
              <p>Použití AT na knihu či členství je pohyb kreditu, nikoli nová peněžní platba.</p>
              <h2>Doklad k nákupu</h2>
              <p>
                Potřebujete-li doklad, napište nám s údaji umožňujícími určit nákup. Údaje z historie nám
                pomohou ho dohledat. Samotný platební pokyn ani stav v historii nedokládá uzavření smlouvy
                nebo přijetí peněz.
              </p>
              <h2>Reklamace a problémy s přístupem</h2>
              <p>
                Popište, co jste zakoupili, co se stalo a jaké řešení požadujete. Přiložte ID objednávky,
                pokud ho znáte. Pokud je třeba doložit platbu, je možné zaslat údaje vztahující se k ní.
                Neposílejte hesla, údaje k platební kartě ani celý bankovní výpis.
              </p>
              <h2>Odstoupení od smlouvy</h2>
              <p>
                Máte-li zákonné právo odstoupit, můžete nám zaslat jednoznačné oznámení. Pro zákonné
                odstoupení bez udání důvodu nemusíte důvod uvádět. Níže uvedená šablona je dobrovolná.
                Použitím odkazu se otevře koncept e-mailu, který je potřeba odeslat.
              </p>
            </>
          ) : (
            <>
              <h2>Payments and history</h2>
              <p>
                Find your QR orders and AT movements in <Link href="/account/credits">Credit</Link>. QR
                payments are checked manually. If you have already paid and the status appears wrong, contact
                us before paying again. Use the enquiry link on the order or send us its ID.
              </p>
              <p>Using AT for a book or membership is a credit movement, not a new monetary payment.</p>
              <h2>Purchase receipts</h2>
              <p>
                If you need a receipt, contact us with enough information to identify the purchase. Your
                account history will help us find it. A payment instruction or history status alone does not
                establish contract conclusion or receipt of money.
              </p>
              <h2>Complaints and access problems</h2>
              <p>
                Describe what you bought, what happened and the remedy you request. Include an order ID if
                known. If payment evidence is needed, you can provide the details of that payment. Do not send
                passwords, card details or a full bank statement.
              </p>
              <h2>Withdrawal from a contract</h2>
              <p>
                If you have a statutory right of withdrawal, you can send us a clear notice. Where you
                exercise a statutory right to withdraw without a reason, you do not need to state one. The
                template below is optional. The link opens an email draft that still needs to be sent.
              </p>
            </>
          )}
          <p>
            <a className="artales-button-secondary" href={withdrawalHref}>
              {isCs ? "Připravit oznámení e-mailem" : "Prepare withdrawal notice by email"}
            </a>
          </p>
          <h2>{isCs ? "Kontakt" : "Contact"}</h2>
          <p className="artales-legal-contact">
            <a href={`mailto:${PURCHASE_SUPPORT_EMAIL}`}>{PURCHASE_SUPPORT_EMAIL}</a>
          </p>
          <p>
            {isCs
              ? "Tyto praktické informace nijak neomezují vaše zákonná práva."
              : "This practical information does not limit your statutory rights."}
          </p>
        </article>
      </main>
    </div>
  );
}
