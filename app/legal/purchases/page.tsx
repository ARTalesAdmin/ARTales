import Link from "next/link";
import MerchantDetails from "@/components/public/MerchantDetails";
import { getCookieLocale } from "@/lib/i18n/server";
import { WITHDRAWAL_WEB_OPEN } from "@/lib/withdrawalContract";
import { withdrawalNoticeHref } from "@/lib/purchaseContact";
import { InfoPage, InfoEmail, infoMetadata } from "../info";

export const dynamic = "force-dynamic";
export const generateMetadata = () => infoMetadata("purchases");

export default async function PurchaseHelpPage() {
  const locale = await getCookieLocale();
  const cs = locale === "cs";
  return (
    <InfoPage current="purchases" locale={locale}>
      {cs ? (
        <>
          <h2>Platba a stav objednávky</h2>
          <p>
            V části <Link href="/account/credits">Kredit</Link> vidíte historii
            QR objednávek a pohybů AT. QR platby prověřujeme ručně. Pokud jste
            již zaplatili a stav neodpovídá, neplaťte znovu. Použijte odkaz na
            dotaz u objednávky nebo nám napište její ID.
          </p>
          <p>
            Použití AT na knihu či členství je pohyb kreditu, nikoli nová
            peněžní platba.
          </p>
          <h2>Doklad k nákupu</h2>
          <p>
            Vydané doklady a potvrzení najdete u příslušné objednávky v části <Link href="/account/credits">AT kredity</Link>. Pokud potřebný doklad chybí, napište nám s údaji, podle kterých nákup dohledáme. Na požádání vám vystavíme doklad k uskutečněnému nákupu. QR platební pokyn není
            dokladem o přijetí platby ani potvrzením uzavřené smlouvy.
          </p>
          <h2>Reklamace a vady digitálního obsahu</h2>
          <p>
            Pokud zakoupený obsah nebo služba neodpovídá sjednaným vlastnostem
            nebo není dostupná, napište nám. Uveďte, čeho se reklamace týká, jak
            se vada projevuje a jaké řešení požadujete. Přiložte ID objednávky,
            pokud ho znáte.
          </p>
          <p>
            Přijetí reklamace a způsob jejího vyřízení vám potvrdíme. U
            digitálního obsahu a digitálních služeb se reklamace vyřizuje v době
            přiměřené povaze a účelu plnění. Podle okolností můžete mít právo na
            odstranění vady, přiměřenou slevu nebo odstoupení od smlouvy.
            Zákonná práva při vadách tím nejsou dotčena.
          </p>
          <h2>Odstoupení od smlouvy</h2>
          <p>
            Spotřebitel může od smlouvy o digitálním obsahu nebo službě uzavřené
            na dálku zpravidla odstoupit bez udání důvodu do 14 dnů od jejího
            uzavření. Výjimky závisejí na druhu plnění a splnění zákonných
            podmínek. Samotné připsání nebo použití AT neznamená automaticky
            vzdání se práva odstoupit.
          </p>
          <p>
            U placeného digitálního obsahu dodaného ihned může právo zaniknout,
            jen pokud jste předem výslovně souhlasili se zahájením plnění během
            lhůty, vzali na vědomí zánik tohoto práva a obdrželi zákonem
            požadované potvrzení. U služby platí odlišná pravidla, zejména pro
            její úplné splnění. Pokud poučení o odstoupení chybí, zákonná lhůta
            se může prodloužit.
          </p>
          <p>
            Chcete-li odstoupit, zašlete nám jednoznačné oznámení. Můžete využít
            níže uvedenou dobrovolnou šablonu. Otevře koncept e-mailu, který je
            potřeba odeslat. Pokud vám vznikne právo na vrácení peněz, vrátíme
            je nejpozději do 14 dnů od odstoupení, zpravidla stejným platebním
            prostředkem, není-li dohodnuto jinak.
          </p>
        </>
      ) : (
        <>
          <h2>Payments and order status</h2>
          <p>
            Visit <Link href="/account/credits">Credit</Link> to see your QR
            orders and AT transactions. We verify QR payments manually. If you
            have already paid but the status appears wrong, please do not pay
            again. Use the enquiry link on the order or send us its ID.
          </p>
          <p>
            Using AT for a book or membership is a credit transaction, not a new
            monetary payment.
          </p>
          <h2>Purchase receipts</h2>
          <p>
            Issued receipts and confirmations are available with the relevant order in <Link href="/account/credits">AT Credits</Link>. If the document you need is missing, contact us with enough information to identify the purchase. On request, we will issue a receipt for a completed purchase. A QR payment
            instruction is not proof of receipt of money or confirmation that a
            contract was concluded.
          </p>
          <h2>Complaints and defects in digital content</h2>
          <p>
            If purchased content or services do not match what was agreed or are
            unavailable, please contact us. Explain what you are complaining
            about, how the problem appears and the remedy you seek. Include the
            order ID if known.
          </p>
          <p>
            We will acknowledge your complaint and confirm its outcome.
            Complaints about digital content and services must be handled within
            a period appropriate to the nature and purpose of the provision.
            Depending on the circumstances, you may be entitled to a remedy,
            proportionate price reduction or withdrawal. Your statutory rights
            regarding defects remain unaffected.
          </p>
          <h2>Withdrawal from a contract</h2>
          <p>
            Consumers generally have 14 days from concluding a distance contract
            for digital content or services to withdraw without giving a reason.
            Exceptions depend on the type of provision and whether the legal
            conditions are met. Merely receiving or spending AT does not
            automatically waive the right of withdrawal.
          </p>
          <p>
            For paid digital content supplied immediately, the right may be lost
            only if you expressly consented in advance to performance during the
            withdrawal period, acknowledged the loss of that right and received
            the required confirmation. Different rules apply to services,
            particularly on full performance. If the required withdrawal
            information is missing, the statutory period may be extended.
          </p>
          <p>
            To withdraw, send us a clear notice. You may use the optional
            template below. It opens an email draft that still needs to be sent.
            If you are entitled to a refund, we will return the money within the
            applicable 14-day period after withdrawal, normally using the
            original means of payment unless agreed otherwise.
          </p>
        </>
      )}
      <div className="artales-info-note">
        <p className="artales-info-actions">
          {WITHDRAWAL_WEB_OPEN && <Link className="artales-info-action" href="/legal/withdrawal">{cs ? "Odstoupit od smlouvy" : "Withdraw from a contract"}</Link>}
          <a
            className="artales-info-action"
            href={withdrawalNoticeHref(locale)}
          >
            {cs
              ? "Připravit oznámení o odstoupení"
              : "Prepare a withdrawal notice"}
          </a>
        </p>
        <p>
          {cs
            ? "Můžete nám také napsat přímo na "
            : "You can also contact us directly at "}
          <InfoEmail />.
        </p>
        <p>
          {cs
            ? "Nikdy neposílejte heslo, údaje k platební kartě ani celý bankovní výpis."
            : "Never send passwords, card details or a full bank statement."}
        </p>
      </div>
      <h2>
        {cs ? "Mimosoudní řešení sporů" : "Alternative dispute resolution"}
      </h2>
      <p>
        {cs
          ? "Nepodaří-li se spotřebitelský spor vyřešit přímo s námi, můžete se obrátit na Českou obchodní inspekci (ČOI). Návrh můžete podat do jednoho roku od prvního uplatnění nároku u nás. "
          : "If a consumer dispute cannot be resolved directly with us, you may contact the Czech Trade Inspection Authority (ČOI). You may submit a proposal within one year of first raising the claim with us. "}
        <a href="https://coi.gov.cz/mimosoudni-reseni-spotrebitelskych-sporu-adr/">
          {cs
            ? "Informace a podání návrhu na webu ČOI"
            : "Information and application on the ČOI website"}
        </a>
        .
      </p>
      <MerchantDetails locale={locale} role="seller" />
    </InfoPage>
  );
}
