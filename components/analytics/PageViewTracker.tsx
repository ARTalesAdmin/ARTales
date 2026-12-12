"use client";

import { useEffect, useRef, useState } from "react";
import { usePathname } from "next/navigation";
import {
  ANALYTICS_NOTICE_VERSION, normalizeAnalyticsPath,
  type AnalyticsChoice, type AnalyticsStatus,
} from "@/lib/analyticsConsent";

type Status = AnalyticsStatus | "loading" | "unavailable";

function isChoice(value: unknown): value is AnalyticsStatus {
  return value === "allowed" || value === "necessary" || value === "undecided";
}

const requestOptions = {
  credentials: "same-origin", cache: "no-store", referrerPolicy: "no-referrer",
} as const;

export default function PageViewTracker({ locale }: { locale: "cs" | "en" }) {
  const pathname = usePathname();
  const path = normalizeAnalyticsPath(pathname);
  const [status, setStatus] = useState<Status>("loading");
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);
  const trackedPath = useRef<string | null>(null);
  const revision = useRef(0);

  useEffect(() => {
    // Cleanup the obsolete indefinitely persistent identifier without reading
    // its value. Never create an analytics ID in localStorage.
    try { window.localStorage.removeItem("artales_analytics_session_id"); } catch { /* blocked storage */ }
  }, []);

  useEffect(() => {
    trackedPath.current = null;
    if (!path) return;
    let active = true;
    const refresh = async () => {
      const attempt = ++revision.current;
      try {
        const response = await fetch("/api/analytics/consent", requestOptions);
        const result = await response.json();
        if (active && attempt === revision.current) {
          setStatus(response.ok && isChoice(result.choice) ? result.choice : "unavailable");
        }
      } catch {
        if (active && attempt === revision.current) setStatus("unavailable");
      }
    };
    void refresh();
    window.addEventListener("focus", refresh);
    return () => { active = false; window.removeEventListener("focus", refresh); };
  }, [pathname, path]);

  useEffect(() => {
    if (!path || status !== "allowed" || busy || trackedPath.current === pathname) return;
    trackedPath.current = pathname;
    // No query, fragment, referrer, account ID, user-agent or client session ID.
    void fetch("/api/analytics/page-view", {
      ...requestOptions, method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ path }), keepalive: true,
    }).catch(() => { /* analytics is optional */ });
  }, [pathname, path, status, busy]);

  async function choose(choice: AnalyticsChoice) {
    if (busy) return;
    ++revision.current;
    setBusy(true);
    setFailed(false);
    try {
      const response = await fetch("/api/analytics/consent", {
        ...requestOptions, method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ choice, noticeVersion: ANALYTICS_NOTICE_VERSION }),
      });
      const result = await response.json();
      if (!response.ok || result.ok !== true || result.choice !== choice) throw new Error("Preference not saved");
      ++revision.current;
      setStatus(choice);
    } catch {
      setStatus("unavailable");
      setFailed(true);
    } finally {
      setBusy(false);
    }
  }

  const settings = path === "/legal/privacy";
  // No popup over an immersive reader or on a private page. The privacy
  // page always offers both choices; undecided reader sessions are untracked.
  if (!path || (!settings && (path.startsWith("/reader/") || status !== "undecided") && !failed)) return null;
  const cs = locale === "cs";
  return (
    <section id={settings ? "artales-analytics-preferences" : undefined}
      className={settings ? "artales-analytics-preferences" : "artales-analytics-preferences artales-analytics-preferences--notice"}
      aria-label={cs ? "Nastavení soukromí" : "Privacy preferences"}>
      <h2>{cs ? "Vaše soukromí" : "Your privacy"}</h2>
      <p>{cs
        ? "Nezbytné cookies a úložiště slouží k fungování ARTales a vašim nastavením. Volitelná analytika nám pomáhá měřit návštěvy veřejných stránek a zájem o knihy bez ukládání identity vašeho účtu."
        : "Necessary cookies and storage support ARTales and your preferences. Optional analytics helps us measure public page visits and interest in books without recording your account identity."}</p>
      {!settings && <p><a href="/legal/privacy#artales-analytics-preferences">{cs ? "Informace a změna volby" : "Information and change your choice"}</a></p>}
      <div className="artales-analytics-preferences__actions">
        <button type="button" disabled={busy} onClick={() => void choose("necessary")}>{cs ? "Pouze nezbytné" : "Necessary only"}</button>
        <button type="button" disabled={busy} onClick={() => void choose("allowed")}>{cs ? "Povolit analytiku" : "Enable analytics"}</button>
      </div>
      <p role="status">{failed || status === "unavailable"
        ? (cs ? "Volbu se nepodařilo ověřit nebo uložit. Můžete ji zkusit znovu." : "Your choice could not be verified or saved. You can try again.")
        : status === "allowed" ? (cs ? "Analytika povolena." : "Analytics enabled.")
        : status === "necessary" ? (cs ? "Pouze nezbytné." : "Necessary only.")
        : (cs ? "Analytika je bez vašeho souhlasu vypnuta." : "Analytics is off without your consent.")}</p>
    </section>
  );
}
