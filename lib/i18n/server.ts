import { cookies, headers } from "next/headers";
import { defaultPublicLocale, normalizeLocale, type SupportedLocale } from "@/lib/i18n/config";

import { CATALOGUE_LOCALE_HEADER } from "@/lib/seo/catalogue";

export async function getExplicitCatalogueLocale(): Promise<SupportedLocale|null> {
  const raw=(await headers()).get(CATALOGUE_LOCALE_HEADER);
  return raw==="cs" || raw==="en" ? raw : null;
}

export async function getCookieLocale(): Promise<SupportedLocale> {
  const explicit=await getExplicitCatalogueLocale();
  if (explicit) return explicit;
  const cookieStore = await cookies();
  return normalizeLocale(cookieStore.get("artales_locale")?.value) ?? defaultPublicLocale;
}

export function resolveProfileLocale(profile: { preferred_locale?: string | null } | null | undefined, cookieLocale: SupportedLocale): SupportedLocale {
  return normalizeLocale(profile?.preferred_locale) ?? cookieLocale;
}
