import { SITE_ORIGIN, languageUrl } from "./catalogue";
import type { SupportedLocale } from "@/lib/i18n/config";

export function serializeJsonLd(value: unknown) {
  return JSON.stringify(value).replace(/[<>&\u2028\u2029]/g, c => "\\u"+c.charCodeAt(0).toString(16).padStart(4,"0"));
}
export function breadcrumb(path: string, label: string, parentPath: string, parentLabel: string, locale: SupportedLocale) {
  return {"@type":"BreadcrumbList",itemListElement:[
    {"@type":"ListItem",position:1,name:"ARTales",item:languageUrl("/",locale)},
    {"@type":"ListItem",position:2,name:parentLabel,item:languageUrl(parentPath,locale)},
    {"@type":"ListItem",position:3,name:label,item:languageUrl(path,locale)}
  ]};
}
export function catalogueSchema(entity: Record<string,unknown>, crumbs: ReturnType<typeof breadcrumb>) {
  return {"@context":"https://schema.org","@graph":[entity,crumbs]};
}
export function publicImageUrl(image: string | null) {
  // URLs produced by the existing guarded catalogue media helper only.
  if (!image?.startsWith("/api/media/catalogue?")) return undefined;
  return SITE_ORIGIN+image;
}
