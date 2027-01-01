import { catalogueShard } from "@/lib/seo/catalogue.server";
import { CATALOGUE_PAGES, INFO_PAGES, CATALOGUE_SECTIONS, parseShard, sitemapUrlsetXml, type CatalogueSection } from "@/lib/seo/catalogue";
import { canIndexRequest, xmlResponse, unavailableSitemap } from "@/lib/seo/http";
export const dynamic = "force-dynamic";
export async function GET(request: Request, {params}: {params:Promise<{section:string;page:string}>}) {
  if (!canIndexRequest(request)) return unavailableSitemap(404);
  const {section,page} = await params;
  const n = parseShard(page);
  if (!n) return unavailableSitemap(404);
  if (section==="pages") return n===1 ? xmlResponse(sitemapUrlsetXml([...CATALOGUE_PAGES,...INFO_PAGES])) : unavailableSitemap(404);
  if (!(CATALOGUE_SECTIONS as readonly string[]).includes(section)) return unavailableSitemap(404);
  try {
    const paths = await catalogueShard(section as CatalogueSection,n);
    return paths.length ? xmlResponse(sitemapUrlsetXml(paths)) : unavailableSitemap(404);
  } catch { return unavailableSitemap(503); }
}
