"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { LEGAL_SCREEN_V1_ENABLED } from "@/lib/legal/featureFlag";
import { CANDIDATES_AB_ENABLED } from "@/lib/candidates/featureFlag";
import {SEMANTIC_PIPELINE_ENABLED} from "@/lib/semantic/featureFlag";
import type { SupportedLocale } from "@/lib/i18n/config";
import styles from "./MemberZoneNav.module.css";

type NavItem = { href: string; label: string };
type NavGroup = { id: string; title: string; hint: string; links: NavItem[] };

function isActivePath(pathname: string, href: string) {
  if (href === "/member") return pathname === href;
  return pathname === href || pathname.startsWith(href + "/");
}

export default function MemberZoneNav({ role, assignedOpenCount=0, pendingQrCount, locale = "cs" }: { locale?: SupportedLocale; role: string | null; assignedOpenCount?:number; pendingQrCount?:number|null }) {
  const pathname = usePathname();
  const cs = locale === "cs";
  const editor = role === "admin" || role === "editor";
  const admin = role === "admin";

  // The sidebar shows only navigable destinations for the current role.
  // Route guards and RLS remain authoritative for access control.
  const groups: NavGroup[] = [
    {
      id: "discovery",
      title: (cs ? "VÝBĚR TITULŮ" : "TITLE SELECTION"),
      hint: (cs ? "Náměty a posouzení" : "Ideas and assessment"),
      links: [
        ...(admin ? [{ href: "/member/admin/prescreen/shadow", label: (cs ? "Prescreen" : "Preliminary review") }] : []),
        ...(editor && CANDIDATES_AB_ENABLED
          ? [{ href: "/member/candidates", label: (cs ? "Kandidáti" : "Candidates") }]
          : []),
        ...(editor && LEGAL_SCREEN_V1_ENABLED
          ? [{ href: "/member/legal", label: (cs ? "Právní screen" : "Legal review") }]
          : []),
      ],
    },
    {
      id: "editorial",
      title: (cs ? "REDAKCE A KATALOG" : "EDITORIAL & CATALOGUE"),
      hint: (cs ? "Obsah a jeho uspořádání" : "Content and organisation"),
      links: editor
        ? [
            ...(SEMANTIC_PIPELINE_ENABLED ? [{href:"/member/editorial-pipeline",label:(cs ? "Redakční úkoly" : "Editorial tasks")}] : []),
            { href: "/member/works", label: (cs ? "Díla" : "Works") },
            { href: "/member/block-formats", label: (cs ? "Formáty bloků" : "Block formats") },
            { href: "/member/authors", label: (cs ? "Autoři" : "Authors") },
            { href: "/member/collections", label: (cs ? "Kolekce" : "Collections") },
            { href: "/member/tags", label: (cs ? "Tagy" : "Tags") },
            { href: "/member/resources", label: (cs ? "Materiály a nástroje" : "Resources and tools") },
          ]
        : [],
    },
    {
      id: "community",
      title: (cs ? "KOMUNITA A ČTENÁŘI" : "COMMUNITY & READERS"),
      hint: (cs ? "Podněty a přístupy" : "Submissions and access"),
      links: [
        { href: "/member/submissions", label: (cs ? "Příspěvky" : "Submissions") },
        { href: "/member/community", label: (cs ? "Komunitní procesor" : "Community workflow") },
        { href: "/member/entitlements", label: (cs ? "Nároky čtenářů" : "Reader access") },
        ...(editor ? [{ href: "/member/invites", label: (cs ? "Pozvánky" : "Invitations") }] : []),
      ],
    },
    {
      id: "administration",
      title: (cs ? "SPRÁVA ARTales" : "ARTales ADMINISTRATION"),
      hint: (cs ? "Analytika a provoz" : "Analytics and operations"),
      links: admin
        ? [
            { href: "/member/admin/dashboard", label: (cs ? "Admin přehled" : "Overview") },
            { href: "/member/admin/marketing", label: (cs ? "Marketingová analytika" : "Marketing analytics") },
            { href: "/member/admin/editorial-performance", label: (cs ? "Redakční výkon" : "Editorial performance") },
            { href: "/member/admin/ai-usage", label: (cs ? "Spotřeba AI" : "AI usage") },
            { href: "/member/admin/economics", label: "Finance" },
            { href: "/member/admin/payments", label: (cs ? "QR platby" : "QR payments") },
            { href: "/member/admin/customers", label: (cs ? "Zákazníci" : "Customers") },
          ]
        : [],
    },
  ];

  function navLink(item: NavItem) {
    const active = isActivePath(pathname, item.href);
    return (
      <Link
        key={item.href}
        href={item.href}
        aria-current={active ? "page" : undefined}
        className={[
          "artales-member-nav__link",
          active ? "artales-member-nav__link--active" : "",
        ].filter(Boolean).join(" ")}
      >
        {item.label}
        {item.href==="/member/admin/payments" && pendingQrCount!==undefined && (pendingQrCount===null || pendingQrCount>0)
          ? <span className="artales-member-nav__task-badge" aria-label={pendingQrCount===null?(cs?"Počet nepotvrzených QR objednávek nedostupný":"Pending QR payment count unavailable"):(cs?`${pendingQrCount} QR objednávek bez potvrzené platby`:`${pendingQrCount} QR orders awaiting payment confirmation`)}>{pendingQrCount===null?"?":pendingQrCount}</span> : null}
        {item.href==="/member/editorial-pipeline"&&assignedOpenCount>0
          ?<span className="artales-member-nav__task-badge" aria-label={cs?`${assignedOpenCount} přiřazených nedokončených úkolů`:`${assignedOpenCount} assigned unfinished tasks`}>{assignedOpenCount}</span>:null}
      </Link>
    );
  }

  return (
    <aside className="artales-member-sidebar">
      <p className="artales-member-sidebar__title">{(cs ? "Interní zóna" : "Workspace")}</p>
      <p className="artales-member-sidebar__subtitle">{(cs ? "Redakce a správa ARTales" : "ARTales editorial and administration")}</p>

      <nav className="artales-member-nav" aria-label={cs ? "Navigace interní zóny" : "Workspace navigation"}>
        {navLink({ href: "/member", label: (cs ? "Přehled" : "Overview") })}

        {groups.filter((group) => group.links.length > 0).map((group) => (
          <section
            key={group.id}
            className={"artales-member-nav__group " + styles.section}
            aria-labelledby={"member-nav-" + group.id}
          >
            <div className={styles.sectionHeading}>
              <h2 id={"member-nav-" + group.id} className={styles.sectionTitle}>{group.title}</h2>
              <p className={styles.sectionHint}>{group.hint}</p>
            </div>
            {group.links.map(navLink)}
          </section>
        ))}

        <div className={"artales-member-nav__group " + styles.footer}>
          {navLink({ href: "/account", label: (cs ? "Můj účet" : "My account") })}
          {navLink({ href: "/gallery", label: (cs ? "Galerie" : "Gallery") })}
        </div>
      </nav>
    </aside>
  );
}

