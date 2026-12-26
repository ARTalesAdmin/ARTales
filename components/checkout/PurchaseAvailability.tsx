import Link from "next/link";
import type { SupportedLocale } from "@/lib/i18n/config";

export function PurchaseAvailability({ locale, open }: { locale: SupportedLocale; open: boolean }) {
  if (open) return null;
  const cs = locale === "cs";
  return (
    <aside className="artales-commerce-notice" role="status">
      <strong>{cs ? "Nové platby jsou dočasně pozastavené" : "New payments are temporarily paused"}</strong>
      <p>{cs ? "Stávající kredit a knihovna zůstávají dostupné. Novou platbu nyní neposílej." : "Your existing credit and library remain available. Please do not send a new payment right now."}</p>
      <Link href="/legal/purchases">{cs ? "Informace o platbách" : "Payment information"}</Link>
    </aside>
  );
}
