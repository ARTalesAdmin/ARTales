import Link from "next/link";
import MerchantDetails from "@/components/public/MerchantDetails";
import { cookies } from "next/headers";
import { getCookieLocale } from "@/lib/i18n/server";
import {
  ANALYTICS_CONSENT_COOKIE,
  ANALYTICS_CONSENT_GRANTED,
} from "@/lib/analyticsConsent";
import { InfoPage, InfoEmail, infoMetadata } from "../info";
import { saveAnalyticsPreference } from "./actions";

export const dynamic = "force-dynamic";
export const generateMetadata = () => infoMetadata("privacy");

export default async function PrivacyPage() {
  const locale = await getCookieLocale();
  const cs = locale === "cs";
  const allowed =
    (await cookies()).get(ANALYTICS_CONSENT_COOKIE)?.value ===
    ANALYTICS_CONSENT_GRANTED;
  return (
    <InfoPage current="privacy" locale={locale}>
      <MerchantDetails locale={locale} role="controller" />
      {cs ? (
        <>
          <p>
            Chceme, aby vaše čtení bylo klidné i z pohledu soukromí. Na této
            stránce vysvětlujeme, jaké údaje souvisejí s používáním ARTales a
            jak můžete svá práva uplatnit.
          </p>
          <h2>Jaké údaje a proč</h2>
          <ul>
            <li>
              <strong>Účet a čtení:</strong> e-mail, přihlašovací a profilové
              údaje, nastavení, uložené a odemčené knihy, poznámky, polohu v
              textu a oprávnění zpracováváme pro vytvoření a provoz účtu a
              poskytování požadované služby (plnění smlouvy nebo kroky na vaši
              žádost před jejím uzavřením).
            </li>
            <li>
              <strong>Platby a podpora:</strong> objednávky, kreditové pohyby,
              údaje o platbách a související komunikaci používáme k vyřízení
              požadavků, evidenci transakcí, plnění smluv a zákonných
              povinností, zejména účetních. Údaje z reklamací potřebujeme také k
              ochraně právních nároků.
            </li>
            <li>
              <strong>Bezpečnost a provoz:</strong> technické údaje a provozní
              záznamy slouží k ochraně účtů, prevenci zneužití, odhalování chyb
              a zabezpečení knihovny (oprávněný zájem na bezpečném provozu).
            </li>
            <li>
              <strong>Volitelná analytika:</strong> pouze s vaším souhlasem
              zaznamenáváme navštívené stránky, informace o prohlížeči, zdroj
              návštěvy, identifikátor relace a u přihlášených návštěvníků
              identifikátor účtu. Účelem je porozumět používání knihovny, nikoli
              prodej dat inzerentům.
            </li>
          </ul>
          <p>
            Pro účet je potřeba e-mail a přihlašovací údaje. Bez údajů
            nezbytných pro danou službu nemusí být možné ji poskytnout. Souhlas
            s analytikou není podmínkou čtení ani používání účtu.
          </p>
          <h2>Příjemci údajů</h2>
          <p>
            K provozu využíváme poskytovatele hostingu (Vercel), databáze a
            přihlašování (Supabase) a e-mailových služeb (Zoho a Resend). K
            vyřízení platby a zákonných povinností mohou být potřebné také
            bankovní, účetní nebo příslušné úřední služby. Přístup k údajům má
            pověřený tým podle potřeby výkonu své role.
          </p>
          <h2>Zpracování mimo Evropský hospodářský prostor</h2>
          <p>
            Databáze ARTales je umístěna v EU, provozní funkce webu běží také v
            USA. Poskytovatelé mohou údaje zpracovávat i v dalších zemích.
            Vercel, Supabase a Resend zveřejňují podmínky zpracování včetně
            standardních smluvních doložek pro příslušná mezinárodní předání.
            Informace o konkrétních příjemcích, předáních a kopiích příslušných
            záruk si můžete vyžádat na <InfoEmail />.
          </p>
          <h2>Uchovávání údajů</h2>
          <p>
            Doba závisí na účelu zpracování: trvání účtu a čtenářských
            oprávnění, vyřízení konkrétního požadavku, potřebě zabezpečení,
            ochraně právních nároků a příslušných zákonných lhůtách pro platební
            a účetní záznamy. Výmaz účtu proto nemusí znamenat okamžitý výmaz
            všech údajů.
          </p>
          <h2>Vaše práva</h2>
          <p>
            Můžete požádat o přístup k osobním údajům, jejich opravu, výmaz,
            omezení zpracování nebo přenositelnost, pokud jsou splněny zákonné
            podmínky. Proti zpracování založenému na oprávněném zájmu můžete
            vznést námitku. Souhlas můžete kdykoli odvolat, aniž to ovlivní
            zákonnost dřívějšího zpracování.
          </p>
          <p>
            Žádosti směřujte na <InfoEmail />. Na žádost odpovíme bez zbytečného
            odkladu, nejpozději do jednoho měsíce. Za podmínek GDPR lze tuto
            lhůtu prodloužit o další dva měsíce a o prodloužení vás včas
            informujeme. Stížnost můžete podat u{" "}
            <a href="https://uoou.gov.cz/">Úřadu pro ochranu osobních údajů</a>{" "}
            nebo jiného příslušného dozorového úřadu.
          </p>
          <h2>Cookies a místní úložiště</h2>
          <p>
            Pro přihlášení používáme technické cookies. Jazyk a vzhled si web
            pamatuje pomocí cookies (až jeden rok) a místního úložiště. Čtečka
            ukládá do prohlížeče také nastavení, poznámky a pozici v textu,
            pokud tyto funkce využíváte. Místní úložiště zůstává v zařízení do
            jeho smazání. Volitelná analytika je oddělená a ve výchozím stavu
            vypnutá.
          </p>
        </>
      ) : (
        <>
          <p>
            Reading should be peaceful, including when it comes to privacy. This
            page explains the information involved in using ARTales and how to
            exercise your rights.
          </p>
          <h2>What we process and why</h2>
          <ul>
            <li>
              <strong>Account and reading:</strong> email, sign-in and profile
              details, preferences, saved and unlocked books, notes, reading
              position and access permissions are used to create and operate
              your account and provide the requested service (performance of a
              contract or steps you request before entering into one).
            </li>
            <li>
              <strong>Payments and support:</strong> orders, credit movements,
              payment information and associated correspondence are used to
              handle requests, record transactions, fulfil contracts and meet
              legal duties, particularly accounting obligations. Complaint
              records also help establish or protect legal claims.
            </li>
            <li>
              <strong>Security and operation:</strong> technical information and
              operational logs help protect accounts, prevent misuse, diagnose
              faults and secure the library (our legitimate interest in safe
              operation).
            </li>
            <li>
              <strong>Optional analytics:</strong> only with your consent, we
              record visited pages, browser information, visit source, a session
              identifier and, for signed-in visitors, an account identifier. The
              purpose is to understand use of our library, not to sell data to
              advertisers.
            </li>
          </ul>
          <p>
            An email and sign-in details are needed to create an account.
            Without information necessary for a particular service, we may be
            unable to provide it. Analytics consent is not required for reading
            or account use.
          </p>
          <h2>Recipients of data</h2>
          <p>
            We use hosting (Vercel), database and authentication (Supabase), and
            email services (Zoho and Resend). Banks, accounting services or
            relevant authorities may also need information for payments and
            legal obligations. Authorised team members access information as
            required by their roles.
          </p>
          <h2>Processing outside the European Economic Area</h2>
          <p>
            The ARTales database is located in the EU, and the server functions
            also run in the US. Providers may process data in other countries.
            Vercel, Supabase and Resend publish processing terms that include
            standard contractual clauses for applicable international transfers.
            You may request details of recipients, transfers and copies of
            applicable safeguards at <InfoEmail />.
          </p>
          <h2>Retention</h2>
          <p>
            The duration depends on the purpose: the lifetime of your account
            and access rights, resolution of a particular request, security
            needs, protection of legal claims and the applicable statutory
            periods for payment and accounting records. Deleting an account may
            therefore not immediately erase every record.
          </p>
          <h2>Your rights</h2>
          <p>
            You may request access to personal data, rectification, erasure,
            restriction or portability where the legal conditions are met. You
            may object to processing based on legitimate interests. Consent may
            be withdrawn at any time without affecting the lawfulness of
            processing before withdrawal.
          </p>
          <p>
            Send your request to <InfoEmail />. We respond without undue delay
            and within one month at the latest. Where GDPR permits, the period
            may be extended by two further months and we will inform you in
            time. You may complain to the{" "}
            <a href="https://uoou.gov.cz/">
              Czech Office for Personal Data Protection
            </a>{" "}
            or another competent supervisory authority.
          </p>
          <h2>Cookies and local storage</h2>
          <p>
            We use technical cookies for signing in. The website remembers your
            language and appearance preferences using cookies (up to one year)
            and local storage. The reader also stores preferences, notes and
            reading position in your browser when you use these features. Local
            storage remains on the device until cleared. Optional analytics is
            separate and off by default.
          </p>
        </>
      )}
      <h2 id="analytics">
        {cs ? "Nastavení analytiky" : "Analytics preference"}
      </h2>
      <div className="artales-info-note">
        <p>
          {cs
            ? "Volba platí pro tento prohlížeč po dobu 180 dnů. Při povolení analytiky vznikne identifikátor relace v dočasném úložišti karty prohlížeče. Změnu můžete provést kdykoliv zde. Volba ovlivňuje budoucí záznamy, nikoli údaje zaznamenané dříve."
            : "Your choice applies to this browser for 180 days. If you enable analytics, a session identifier is stored in temporary browser-tab storage. You can change your choice here at any time. The choice affects future records, not data recorded previously."}
        </p>
        <p role="status">
          <strong>
            {allowed
              ? cs
                ? "Analytika je povolena."
                : "Analytics is enabled."
              : cs
                ? "Analytika je vypnuta."
                : "Analytics is off."}
          </strong>
        </p>
        <form action={saveAnalyticsPreference} className="artales-info-actions">
          <button
            type="submit"
            className="artales-info-action"
            name="analytics"
            value="allow"
          >
            {cs ? "Povolit analytiku" : "Allow analytics"}
          </button>
          <button
            type="submit"
            className="artales-info-action"
            name="analytics"
            value="deny"
          >
            {cs ? "Nepovolit analytiku" : "Do not allow analytics"}
          </button>
        </form>
      </div>
      <p>
        {cs
          ? "Máte-li dotaz ke zpracování údajů, využijte "
          : "For questions about how data is handled, see "}
        <Link href="/legal/contact">
          {cs ? "kontaktní stránku" : "our contact page"}
        </Link>
        .
      </p>
    </InfoPage>
  );
}
