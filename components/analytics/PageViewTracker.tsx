"use client";

import { useEffect } from "react";
import { usePathname } from "next/navigation";
import { hasAnalyticsConsent } from "@/lib/analyticsConsent";

function getSessionId() {
  const key = "artales_analytics_tab_id";
  const existing = window.sessionStorage.getItem(key);
  if (existing) return existing;
  const next = crypto.randomUUID();
  window.sessionStorage.setItem(key, next);
  return next;
}

export default function PageViewTracker() {
  const pathname = usePathname();

  useEffect(() => {
    if (!pathname || !hasAnalyticsConsent(document.cookie)) return;
    try {
      // Do not collect query strings, fragments or cross-site referrer paths.
      const payload = JSON.stringify({
        path: window.location.pathname,
        referrer: document.referrer ? new URL(document.referrer).origin : null,
        sessionId: getSessionId(),
      });
      if (navigator.sendBeacon) {
        navigator.sendBeacon(
          "/api/analytics/page-view",
          new Blob([payload], { type: "application/json" }),
        );
        return;
      }
      void fetch("/api/analytics/page-view", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: payload,
        keepalive: true,
      }).catch(() => undefined);
    } catch {
      // Unavailable storage or browser restrictions must not interfere with reading.
    }
  }, [pathname]);

  return null;
}
