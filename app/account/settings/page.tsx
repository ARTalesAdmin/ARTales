import Link from "next/link";
import { requireCompletedAccountProfile } from "@/lib/account";
import { getPublicDictionary } from "@/lib/i18n/public";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { updateReaderPreferences } from "./actions";
import {updateContactPreference} from "./contactActions";
import {readContactPreference} from "@/lib/contactPreferenceServer";
import ThemeToggle from "@/components/theme/ThemeToggle";
import ReaderPreferencesForm from "@/components/account/ReaderPreferencesForm";

export const dynamic = "force-dynamic";

type PageProps = {
  searchParams: Promise<{ error?: string; success?: string }>;
};

export default async function AccountSettingsPage({ searchParams }: PageProps) {
  const profile = await requireCompletedAccountProfile("/account/settings");
  const { error, success } = await searchParams;
  const cookieLocale = await getCookieLocale();
  const locale = resolveProfileLocale(profile, cookieLocale);
  const dictionary = getPublicDictionary(locale).account.settings;
  const cs=locale==='cs';
  const contact=await readContactPreference(profile.id);

  return (
    <section className="artales-account-page artales-account-page--narrow">
      <p className="artales-account-kicker">{dictionary.kicker}</p>
      <h1>{dictionary.title}</h1>
      <p className="artales-account-lede">{dictionary.lede}</p>

      {error === "save" ? <p className="artales-account-alert">{dictionary.saveError}</p> : null}
      {success === "settings" ? <p className="artales-account-success">{dictionary.saveSuccess}</p> : null}

      <section className="artales-account-theme-card" aria-label={dictionary.siteTheme}>
        <div>
          <p className="artales-account-card__label">{dictionary.siteTheme}</p>
          <h2>{dictionary.siteTheme}</h2>
          <p>{dictionary.siteThemeHelp}</p>
        </div>
        <ThemeToggle
          labels={{
            light: dictionary.siteThemeLight,
            dark: dictionary.siteThemeDark,
            aria: dictionary.siteTheme,
          }}
        />
      </section>

      <section className="artales-account-card">
        <h2>{cs?"Soukromí a komunikace":"Privacy and communication"}</h2>
        <p>{cs?"Vyberte, kde vás máme přednostně kontaktovat ohledně účtu a podpory.":"Choose where you prefer to be contacted about your account and support."}</p>
        <p className="artales-account-muted">{cs?"Nejde o marketingový souhlas. Potvrzení plateb a důležitá bezpečnostní oznámení mohou přijít e-mailem nezávisle na této volbě. Automatické zasílání dalších zpráv se zavádí postupně.":"This is not marketing consent. Payment confirmations and important security notices may arrive by email regardless of this choice. Automated delivery of other messages is being introduced gradually."}</p>
        <p><Link href="/legal/privacy#analytics">{cs?"Ochrana soukromí a nastavení analytiky":"Privacy notice and analytics preferences"}</Link></p>
        {error==="contact"?<p role="alert">{cs?"Preferenci se nepodařilo uložit.":"Your preference could not be saved."}</p>:null}
        {success==="contact"&&contact.channel?<p role="status">{cs?"Preference byla uložena.":"Your preference was saved."}</p>:null}
        {contact.available?<form action={updateContactPreference}>
          <fieldset className="artales-contact-options">
            <legend>{cs?"Preferovaný kanál":"Preferred channel"}</legend>
            <label><input type="radio" name="preferred_contact_channel" value="email" defaultChecked={contact.channel==="email"} required/> E-mail</label>
            <label><input type="radio" name="preferred_contact_channel" value="inbox" defaultChecked={contact.channel==="inbox"} required/> Inbox</label>
          </fieldset>
          {contact.channel===null?<p>{cs?"Dosud nepotvrzeno. Výchozí kontakt: e-mail.":"Not confirmed yet. Default contact: email."}</p>:null}
          <button type="submit" className="artales-button-primary">{cs?"Uložit preferenci":"Save preference"}</button>
        </form>:<p role="status">{cs?"Nastavení komunikace nyní není dostupné.":"Contact preferences are currently unavailable."}</p>}
      </section>

      <ReaderPreferencesForm
        action={updateReaderPreferences}
        copy={dictionary}
        defaults={{
          preferredLocale: profile.preferred_locale === "cs" ? "cs" : "en",
          theme: profile.reader_theme === "script" || profile.reader_theme === "dark" ? profile.reader_theme : "light",
          width: profile.reader_width === "narrow" || profile.reader_width === "wide" ? profile.reader_width : "normal",
          density: profile.reader_density === "compact" ? "compact" : "comfortable",
          fontScale: Number(profile.reader_font_scale ?? 1),
        }}
      />
    </section>
  );
}

