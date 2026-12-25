import Link from "next/link";
import MerchantDetails from "@/components/public/MerchantDetails";
import { getCookieLocale } from "@/lib/i18n/server";
import { InfoPage, infoMetadata } from "../info";

export const dynamic = "force-dynamic";
export const generateMetadata = () => infoMetadata("contact");

export default async function ContactPage() {
  const locale = await getCookieLocale();
  return (
    <InfoPage current="contact" locale={locale}>
      <MerchantDetails locale={locale} role="operator" />
      {locale === "cs" ? (
        <>
          <h2>Knihy a edice</h2>
          <p>
            Máte tip na nové dílo, našli jste chybu nebo nám chcete pomoci s
            překladem? Uveďte autora, název a podle možností odkaz nebo zdroj. U
            právního podnětu připojte informaci o dotčeném díle a právu, které
            uplatňujete.
          </p>
          <h2>Účet a technická pomoc</h2>
          <p>
            Popište, co se stalo, a připojte odkaz na dotčenou stránku. Pokud se
            dotaz týká účtu, použijte pokud možno e-mail spojený s účtem. Nikdy
            nám neposílejte heslo.
          </p>
          <h2>Platby a soukromí</h2>
          <p>
            Podrobný postup najdete v částech{" "}
            <Link href="/legal/purchases">Platby a reklamace</Link> a{" "}
            <Link href="/legal/privacy">Ochrana soukromí</Link>. Své požadavky
            můžete zaslat také na výše uvedený e-mail.
          </p>
        </>
      ) : (
        <>
          <h2>Books and editions</h2>
          <p>
            Have a suggestion for a new work, spotted an error or want to help
            with a translation? Include the author, title and, where possible, a
            link or source. For a rights notice, identify the work and the right
            you are asserting.
          </p>
          <h2>Accounts and technical help</h2>
          <p>
            Describe what happened and include a link to the affected page. For
            an account enquiry, use your account email if possible. Never send
            us your password.
          </p>
          <h2>Payments and privacy</h2>
          <p>
            See <Link href="/legal/purchases">Payments and complaints</Link> and{" "}
            <Link href="/legal/privacy">Privacy</Link> for more detail. You can
            also send your request to the email address above.
          </p>
        </>
      )}
    </InfoPage>
  );
}
