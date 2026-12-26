"use client";
import Link from "next/link";
import { usePathname } from "next/navigation";
import type { ReactNode } from "react";

export default function AccountNavLink({ href, children }: { href: string; children: ReactNode }) {
  const path = usePathname();
  const current = path === href || (href !== "/account" && path.startsWith(href + "/"));
  return <Link href={href} className="artales-account-nav__link" aria-current={current ? "page" : undefined}>{children}</Link>;
}
