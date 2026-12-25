import Link from "next/link";
import MerchantDetails from "@/components/public/MerchantDetails";
import { getCookieLocale } from "@/lib/i18n/server";
import { InfoPage, infoMetadata } from "../info";

export const dynamic = "force-dynamic";
export const generateMetadata = () => infoMetadata("terms");

export default async function TermsPage() {
  const locale = await getCookieLocale();
  return (
    <InfoPage current="terms" locale={locale}>
      {locale === "cs" ? (
        <>
          <p>
            ARTales je online knihovna. Veřejnou nabídku si můžete prohlížet bez
            účtu. Čtenářský účet slouží k ukládání vaší knihovny, nastavení
            čtení a přístupových oprávnění.
          </p>
          <h2>Váš účet</h2>
          <p>
            Chraňte své přihlašovací údaje a používejte účet pro vlastní čtení.
            Pokud máte podezření na zneužití účtu,{" "}
            <Link href="/legal/contact">ozvěte se nám</Link>. O zpracování
            osobních údajů se dočtete v části{" "}
            <Link href="/legal/privacy">Ochrana soukromí</Link>.
          </p>
          <h2>Užívání knihovny</h2>
          <p>
            Respektujte autorská práva, přístupová oprávnění a ostatní čtenáře.
            Není dovoleno zneužívat účty, narušovat bezpečnost služby ani
            neoprávněně obcházet omezení přístupu. Tato pravidla neomezují
            oprávněné užití volných děl ani zákonné výjimky z autorského práva.
          </p>
          <h2>Dostupnost a opravy</h2>
          <p>
            Edice průběžně doplňujeme a opravujeme. Technická údržba, zjištěná
            chyba nebo oprávněný požadavek nositele práv mohou vést k dočasnému
            omezení či stažení konkrétní edice. Pokud se změna dotkne vašeho
            sjednaného přístupu, zůstávají zachována vaše smluvní a zákonná
            práva.
          </p>
          <h2>Přístup a nákupy</h2>
          <p>
            Rozsah přístupu závisí na konkrétní edici a oprávnění vašeho účtu.
            Informace o evidovaných platbách, dokladech a uplatnění vašich práv
            najdete v části{" "}
            <Link href="/legal/purchases">Platby a reklamace</Link>. Tyto obecné
            podmínky samy o sobě nezakládají povinnost platit a nemění dříve
            sjednané podmínky nákupu.
          </p>
        </>
      ) : (
        <>
          <p>
            ARTales is an online library. You can browse the public catalogue
            without an account. A reader account helps you keep your library,
            reading preferences and access rights together.
          </p>
          <h2>Your account</h2>
          <p>
            Keep your sign-in details secure and use your account for your own
            reading. If you suspect someone has misused your account,{" "}
            <Link href="/legal/contact">get in touch</Link>. Our{" "}
            <Link href="/legal/privacy">Privacy notice</Link> explains how
            personal data is handled.
          </p>
          <h2>Using the library</h2>
          <p>
            Respect copyright, access rights and other readers. Do not misuse
            accounts, compromise the security of the service or unlawfully
            bypass access controls. These rules do not restrict lawful use of
            public-domain works or statutory copyright exceptions.
          </p>
          <h2>Availability and corrections</h2>
          <p>
            We continually improve and correct our editions. Maintenance, an
            identified error or a valid rights-holder request may require
            temporary restrictions or removal of a particular edition. If a
            change affects your agreed access, your contractual and statutory
            rights remain intact.
          </p>
          <h2>Access and purchases</h2>
          <p>
            Access depends on the edition and the permissions associated with
            your account. See{" "}
            <Link href="/legal/purchases">Payments and complaints</Link> for
            information about recorded payments, receipts and exercising your
            rights. These general terms do not themselves create a payment
            obligation or change previously agreed purchase terms.
          </p>
        </>
      )}
      <MerchantDetails locale={locale} role="operator" />
    </InfoPage>
  );
}
