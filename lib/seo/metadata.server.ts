import type { Metadata } from "next";
import { headers } from "next/headers";
import { CATALOGUE_LOCALE_HEADER, SITE_ORIGIN, alternates, isCataloguePath, languageUrl, productionIndexing } from "./catalogue";
import type { SupportedLocale } from "@/lib/i18n/config";
import { getCookieLocale } from "@/lib/i18n/server";

export async function seoContext() {
  const request = await headers();
  const raw = request.get(CATALOGUE_LOCALE_HEADER);
  const explicit: SupportedLocale | null = raw === "en" || raw === "cs" ? raw : null;
  return { locale:explicit ?? await getCookieLocale(), explicit, index:productionIndexing(request.get("host"),process.env.VERCEL_ENV) };
}
export function cleanMetadataText(value: string | null | undefined, max = 180) {
  const text = (value ?? "").replace(/[\u0000-\u001f\u007f]/g," ").replace(/\s+/g," ").trim();
  const chars = Array.from(text);
  return chars.length <= max ? text : chars.slice(0,max-1).join("").trimEnd()+"…";
}
export const noIndex: Metadata = {robots:{index:false,follow:false}};
export function publicMetadata(options:{path:string;locale:SupportedLocale;explicit:SupportedLocale|null;index:boolean;title:string;description:string;image?:string|null}): Metadata {
  const {path,locale,explicit,index}=options;
  const title=cleanMetadataText(options.title,120)||"ARTales";
  const description=cleanMetadataText(options.description);
  const catalogue=isCataloguePath(path);
  const canonical=catalogue ? languageUrl(path,explicit??"en") : SITE_ORIGIN+path;
  const ogImage=options.image ? new URL(options.image,SITE_ORIGIN).toString() : SITE_ORIGIN+"/brand/artales-logo-light.webp";
  return {
    title: path==="/"?{absolute:title}:title,
    description,
    robots:{index,follow:index},
    alternates:{canonical,...(catalogue?{languages:alternates(path)}:{})},
    openGraph:{type:"website",siteName:"ARTales",title,description,url:canonical,locale:locale==="cs"?"cs_CZ":"en_US",images:[{url:ogImage}]},
    twitter:{card:"summary_large_image",title,description,images:[ogImage]},
  };
}
