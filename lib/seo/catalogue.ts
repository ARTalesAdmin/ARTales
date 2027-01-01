// D5: single source of truth for crawlable catalogue routes and language URLs.
import type { SupportedLocale } from "../i18n/config";

export const SITE_ORIGIN = "https://artales.net";
export const CATALOGUE_LOCALE_HEADER = "x-artales-catalogue-locale";
export const LOCALES = ["en", "cs"] as const;
export const CATALOGUE_PAGES = ["/", "/gallery", "/authors", "/collections"] as const;
export const INFO_PAGES = ["/credits", "/hall", "/roadmap", "/legal", "/legal/contact", "/legal/editions", "/legal/purchases", "/legal/privacy", "/legal/terms"] as const;
export const CATALOGUE_SECTIONS = ["works", "authors", "collections"] as const;
export type CatalogueSection = typeof CATALOGUE_SECTIONS[number];
const prefixes = { works: "/work/", authors: "/author/", collections: "/collections/" };
export const SITEMAP_SHARD_SIZE = 2000;
export const SITEMAP_QUERY_SIZE = 250;

export function productionIndexing(host: string | null, deployment: string | undefined) {
  return deployment === "production" && host?.toLowerCase() === "artales.net";
}
export function validSlug(slug: unknown): slug is string {
  return typeof slug === "string" && slug.length > 0 && slug.length <= 240 && /^[a-z0-9_-]+$/i.test(slug);
}
export function catalogueDetailPath(section: CatalogueSection, slug: string) {
  if (!validSlug(slug)) throw new Error("invalid_catalogue_slug");
  return prefixes[section] + slug;
}
export function isCataloguePath(path: string) {
  return (CATALOGUE_PAGES as readonly string[]).includes(path) ||
    CATALOGUE_SECTIONS.some(section => path.startsWith(prefixes[section]) && validSlug(path.slice(prefixes[section].length)));
}
export function isIndexablePath(path: string) {
  return isCataloguePath(path) || (INFO_PAGES as readonly string[]).includes(path);
}
export function explicitCatalogueLocale(path: string, values: readonly string[]): SupportedLocale | null {
  return isCataloguePath(path) && values.length === 1 && (values[0] === "cs" || values[0] === "en") ? values[0] : null;
}
export function languageUrl(path: string, locale: SupportedLocale) {
  if (!isCataloguePath(path)) throw new Error("invalid_catalogue_path");
  return SITE_ORIGIN + path + "?lang=" + locale;
}
export function alternates(path: string) {
  return { en: languageUrl(path, "en"), cs: languageUrl(path, "cs"), "x-default": languageUrl(path, "en") };
}
export function localCatalogueHref(path: string, locale: SupportedLocale) {
  return isCataloguePath(path) ? path + "?lang=" + locale : path;
}
export function sitemapPath(section: "pages" | CatalogueSection, page: number) {
  return SITE_ORIGIN + "/sitemap-" + section + "-" + page + ".xml";
}
export function shardCount(count: number) {
  if (!Number.isSafeInteger(count) || count < 0) throw new Error("invalid_catalogue_count");
  return Math.ceil(count / SITEMAP_SHARD_SIZE);
}
export function parseShard(value: string) {
  if (!/^[1-9]\d{0,6}\.xml$/.test(value)) return null;
  return Number(value.slice(0,-4));
}
export function xmlEscape(value: string) {
  return value.replace(/[&<>"']/g, c => ({ "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&apos;" }[c]!));
}
const xmlHeader = '<?xml version="1.0" encoding="UTF-8"?>';
export function sitemapIndexXml(counts: Record<CatalogueSection,number>) {
  const locations = [sitemapPath("pages",1)];
  for (const section of CATALOGUE_SECTIONS) {
    const n = shardCount(counts[section]);
    if (locations.length + n > 50000) throw new Error("sitemap_index_limit");
    for (let page=1; page<=n; page++) locations.push(sitemapPath(section,page));
  }
  return xmlHeader + '<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">' +
    locations.map(loc => '<sitemap><loc>' + xmlEscape(loc) + '</loc></sitemap>').join("") + '</sitemapindex>';
}
export function sitemapUrlsetXml(paths: readonly string[]) {
  const entries = [...new Set(paths)];
  if (entries.length*2 > 50000) throw new Error("sitemap_url_limit");
  return xmlHeader + '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">' +
    entries.flatMap(path => isCataloguePath(path)
      ? LOCALES.map(locale => languageUrl(path,locale))
      : (INFO_PAGES as readonly string[]).includes(path) ? [SITE_ORIGIN+path] : [])
    .map(loc => '<url><loc>' + xmlEscape(loc) + '</loc></url>').join("") + '</urlset>';
}
