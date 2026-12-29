import { catalogueCounts } from "@/lib/seo/catalogue.server";
import { sitemapIndexXml } from "@/lib/seo/catalogue";
import { canIndexRequest, xmlResponse, unavailableSitemap } from "@/lib/seo/http";

export const dynamic = "force-dynamic";
export async function GET(request: Request) {
  if (!canIndexRequest(request)) return unavailableSitemap(404);
  try { return xmlResponse(sitemapIndexXml(await catalogueCounts())); }
  catch { return unavailableSitemap(503); }
}
