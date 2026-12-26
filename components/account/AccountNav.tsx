import Link from "next/link";
import AccountNavLink from "./AccountNavLink";
import { canAccessMemberZone, type PermissionProfile } from "@/lib/permissions";
import { getPublicDictionary } from "@/lib/i18n/public";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { getInboxUnreadCount } from "@/lib/inboxServer";
import InboxUnreadCount from "@/components/account/InboxUnreadCount";

export default async function AccountNav({
  profile,
}: {
  profile: PermissionProfile & { preferred_locale?: string | null };
}) {
  const showMemberZone = canAccessMemberZone(profile);
  const cookieLocale = await getCookieLocale();
  const locale = resolveProfileLocale(profile, cookieLocale);
  const dictionary = getPublicDictionary(locale).account.nav;
  const unread = profile.is_active === true ? await getInboxUnreadCount() : null;

  const accountLinks = [
    { href: "/account", label: dictionary.overview },
    { href: "/account/library", label: dictionary.library },
    { href: "/account/inbox", label: locale === "cs" ? "Zprávy" : "Inbox" },
    { href: "/account/credits", label: dictionary.credits },
    { href: "/account/membership", label: dictionary.membership },
    { href: "/account/profile", label: dictionary.profile },
    { href: "/account/security", label: dictionary.security },
    { href: "/account/settings", label: dictionary.settings },
    { href: "/account/community", label: dictionary.community },
  ];

  return (
    <aside className="artales-account-sidebar">
      <p className="artales-account-eyebrow">{dictionary.eyebrow}</p>
      <p className="artales-account-sidebar__hint">{dictionary.hint}</p>
      <nav className="artales-account-nav" aria-label={dictionary.ariaLabel}>
        {accountLinks.map((link) => (
          <AccountNavLink key={link.href} href={link.href}>
            {link.label}
            {link.href === "/account/inbox" ? <InboxUnreadCount count={unread} locale={locale}/> : null}
          </AccountNavLink>
        ))}

        <div className="artales-account-nav__group">
          {showMemberZone ? (
            <Link
              href="/member"
              className="artales-account-nav__link artales-account-nav__link--emphasis"
            >
              {dictionary.memberZone}
            </Link>
          ) : null}
          <Link href="/legal/contact" className="artales-account-nav__link">{locale === "cs" ? "Pomoc a kontakt" : "Help and contact"}</Link>
          <Link href="/gallery" className="artales-account-nav__link">
            {dictionary.gallery}
          </Link>
        </div>
      </nav>
    </aside>
  );
}
