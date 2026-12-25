import Link from "next/link";
import { getCookieLocale } from "@/lib/i18n/server";
import { InfoPage, infoMetadata } from "../info";

export const dynamic = "force-dynamic";
export const generateMetadata = () => infoMetadata("editions");

export default async function EditionsInfoPage() {
  const locale = await getCookieLocale();
  return (
    <InfoPage current="editions" locale={locale}>
      {locale === "cs" ? (
        <>
          <p>
            ARTales vzniká z přesvědčení, že knihy mají zůstat živé a dostupné.
            Klasická díla, nové překlady i další literární texty připravujeme
            tak, aby se daly pohodlně číst a aby byl zřejmý jejich původ.
          </p>
          <h2>Volná díla a autorská práva</h2>
          <p>
            U děl z veřejné domény vycházíme z dostupných údajů o autorovi,
            vydání a zdroji textu. Veřejná doména neznamená, že je každá verze
            díla volná všude na světě. Práva k překladu, ilustracím nebo
            konkrétnímu vydání mohou trvat i po zániku práv k původnímu textu.
          </p>
          <h2>Od zdroje k edici</h2>
          <p>
            Při přípravě edic doplňujeme bibliografické údaje, členění textu,
            obálky, poznámky a opravy. Tyto prvky mohou být chráněny samostatně.
            Naše ediční práce nemění právní status původního volného díla.
          </p>
          <h2>Jazyky a překlady</h2>
          <p>
            Jedno dílo může mít více jazykových edic. Na stránce knihy
            rozlišujeme původní jazyk díla a jazyk konkrétní edice. Překlad je
            samostatná jazyková podoba díla, nikoli náhrada originálu.
          </p>
          <h2>Pomozte nám knihovnu zpřesňovat</h2>
          <p>
            Objevili jste chybu v textu, chybějící údaj nebo sporné označení
            práv? <Link href="/legal/contact">Napište nám</Link> s odkazem a
            případným zdrojem. Rádi se na podnět podíváme.
          </p>
        </>
      ) : (
        <>
          <p>
            ARTales is built on the belief that books should remain alive and
            accessible. We prepare literary classics, translations and other
            works for comfortable reading, with care for their origins.
          </p>
          <h2>Public domain and copyright</h2>
          <p>
            For public-domain works, we consider the available information about
            the author, edition and source. Public domain does not mean every
            version is free to use everywhere. Rights in translations,
            illustrations or individual editions may outlast copyright in the
            original text.
          </p>
          <h2>From source to edition</h2>
          <p>
            Our editorial work may include bibliographic details, text
            structure, covers, notes and corrections. These elements may be
            protected separately. Our work does not change the legal status of
            the underlying public-domain text.
          </p>
          <h2>Languages and translations</h2>
          <p>
            A work may have several language editions. The book page
            distinguishes the original language from that of the individual
            edition. A translation is a distinct language version, not a
            replacement for the original.
          </p>
          <h2>Help us make the library more accurate</h2>
          <p>
            Found a textual error, missing detail or questionable rights
            attribution? <Link href="/legal/contact">Let us know</Link> with a
            link and any relevant source. We welcome your contribution.
          </p>
        </>
      )}
    </InfoPage>
  );
}
