"use server";

import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import {
  ANALYTICS_CONSENT_COOKIE,
  ANALYTICS_CONSENT_DENIED,
  ANALYTICS_CONSENT_GRANTED,
  ANALYTICS_CONSENT_MAX_AGE,
} from "@/lib/analyticsConsent";

export async function saveAnalyticsPreference(formData: FormData) {
  const value = formData.get("analytics");
  if (value !== "allow" && value !== "deny") return;
  const store = await cookies();
  store.set(
    ANALYTICS_CONSENT_COOKIE,
    value === "allow" ? ANALYTICS_CONSENT_GRANTED : ANALYTICS_CONSENT_DENIED,
    {
      path: "/",
      sameSite: "lax",
      secure: process.env.NODE_ENV === "production",
      maxAge: ANALYTICS_CONSENT_MAX_AGE,
    },
  );
  redirect("/legal/privacy#analytics");
}
