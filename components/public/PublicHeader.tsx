import Link from "next/link";
import ArtalesBrand from "@/components/brand/ArtalesBrand";
import { getCurrentProfile } from "@/lib/auth";
import { getPublicDictionary } from "@/lib/i18n/public";
import { getCookieLocale, getExplicitCatalogueLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { localCatalogueHref } from "@/lib/seo/catalogue";
import LocaleSwitcher from "@/components/i18n/LocaleSwitcher";
import { canAccessMemberZone } from "@/lib/permissions";
import PageViewTracker from "@/components/analytics/PageViewTracker";
import ThemeToggle from "@/components/theme/ThemeToggle";
import { getInboxUnreadCount } from "@/lib/inboxServer";
import InboxUnreadCount from "@/components/account/InboxUnreadCount";
import ContactPreferencePanel from "@/components/account/ContactPreferencePanel";
import {readContactPreference} from "@/lib/contactPreferenceServer";

export const dynamic = "force-dynamic";

type PublicHeaderProps = {
  active?:
    | "home"
    | "gallery"
    | "authors"
    | "author"
    | "collection"
    | "work"
    | "reader"
    | "credits"
    | "support"
    | "roadmap"
    | "legal";
};

export default async function PublicHeader({ active }: PublicHeaderProps) {
  const cookieLocale = await getCookieLocale();
  const profile = await getCurrentProfile();
  const currentLocale = await getExplicitCatalogueLocale() ?? resolveProfileLocale(profile, cookieLocale);
  const { public: t } = getPublicDictionary(currentLocale);
  const hasInternalAccess = canAccessMemberZone(profile);
  const isSignedIn = Boolean(profile);
  const [unread,contact] = profile?.is_active === true
    ? await Promise.all([getInboxUnreadCount(),readContactPreference(profile.id)])
    : [null,null];

  return (
    <>
    <PageViewTracker />
    <header className="artales-public-header">
      <ArtalesBrand href={localCatalogueHref("/",currentLocale)} variant="adaptive" size="md" mode="lockup" />
      <nav
        className="artales-public-header__nav"
        aria-label="Public navigation"
      >
        <Link
          className="artales-public-link"
          href={localCatalogueHref("/gallery",currentLocale)}
          aria-current={active === "gallery" ? "page" : undefined}
        >
          {t.gallery}
        </Link>
        <Link
          className="artales-public-link"
          href={localCatalogueHref("/collections",currentLocale)}
          aria-current={active === "collection" ? "page" : undefined}
        >
          {t.collections}
        </Link>
        <Link
          className="artales-public-link"
          href={localCatalogueHref("/authors",currentLocale)}
          aria-current={
            active === "authors" || active === "author" ? "page" : undefined
          }
        >
          {t.authors}
        </Link>

        <Link
          className="artales-public-link"
          href="/credits"
          aria-current={active === "credits" ? "page" : undefined}
        >
          {currentLocale === "cs" ? "AT kredity" : "AT Credits"}
        </Link>

        <Link
          className="artales-public-link"
          href="/hall"
          aria-current={active === "support" ? "page" : undefined}
        >
          {currentLocale === "cs" ? "Síň ARTales" : "ARTales Hall"}
        </Link>

        <Link
          className="artales-public-link"
          href="/roadmap"
          aria-current={active === "roadmap" ? "page" : undefined}
        >
          {currentLocale === "cs" ? "Co se chystá" : "What’s next"}
        </Link>

        <Link
          className="artales-public-link"
          href="/legal"
          aria-current={active === "legal" ? "page" : undefined}
        >
          {currentLocale === "cs" ? "Info" : "Info"}
        </Link>

        <ThemeToggle
          compact
          labels={{
            light: currentLocale === "cs" ? "Světlý" : "Light",
            dark: currentLocale === "cs" ? "Tmavý" : "Dark",
            aria: currentLocale === "cs" ? "Přepnout motiv ARTales" : "Switch ARTales theme",
          }}
        />

        <LocaleSwitcher currentLocale={currentLocale} compact />

        {hasInternalAccess ? (
          <>
            <Link className="artales-public-link" href="/account">
              {t.myAccount} <InboxUnreadCount count={unread} locale={currentLocale}/>
            </Link>
            <Link
              className="artales-public-link artales-public-link--primary"
              href="/member"
            >
              {t.memberZone}
            </Link>
          </>
        ) : isSignedIn ? (
          <Link
            className="artales-public-link artales-public-link--primary"
            href="/account"
          >
            {t.myAccount} <InboxUnreadCount count={unread} locale={currentLocale}/>
          </Link>
        ) : (
          <Link
            className="artales-public-link artales-public-link--primary"
            href="/login"
          >
            {t.signIn}
          </Link>
        )}
      </nav>
    </header>
    {profile && contact?.available && contact.channel===null ? <ContactPreferencePanel key={profile.id} locale={currentLocale}/> : null}
    </>
  );
}
