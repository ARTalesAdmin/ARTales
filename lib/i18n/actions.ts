"use server";

import { cookies, headers } from "next/headers";
import { redirect } from "next/navigation";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { isCataloguePath } from "@/lib/seo/catalogue";
import { normalizeLocale } from "@/lib/i18n/config";
import { createClient } from "@/lib/supabase/server";

export async function setInterfaceLocale(formData: FormData): Promise<void> {
  const locale = normalizeLocale(String(formData.get("locale") ?? "")) ?? "en";
  const cookieStore = await cookies();

  cookieStore.set("artales_locale", locale, {
    httpOnly: false,
    sameSite: "lax",
    secure: process.env.NODE_ENV === "production",
    maxAge: 60 * 60 * 24 * 365,
    path: "/",
  });

  const profile = await getCurrentProfile();

  if (profile && isActiveProfile(profile)) {
    const supabase = await createClient();
    const { error } = await supabase
      .from("profiles")
      .update({ preferred_locale: locale })
      .eq("id", profile.id)
      .eq("is_active", true);

    if (error) {
      console.error("Interface locale profile update failed:", error);
    }
  }

  const next = String(formData.get("next") ?? "");
  if (next.startsWith("/") && !next.startsWith("//") && !next.includes("\\")) {
    const url = new URL(next, "https://artales.net");
    if (url.origin === "https://artales.net") {
      // Keep explicit catalogue language URLs in sync when the existing switcher changes locale.
      if (isCataloguePath(url.pathname) && url.searchParams.has("lang")) url.searchParams.set("lang",locale);
      redirect(url.pathname + url.search);
    }
  }

  const headerStore = await headers();
  const referer = headerStore.get("referer");
  if (referer) {
    try {
      const url = new URL(referer);
      redirect(`${url.pathname}${url.search}` || "/");
    } catch {
      // fall through
    }
  }

  redirect("/");
}
