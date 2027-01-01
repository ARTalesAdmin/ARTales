import { canIndexRequest } from "@/lib/seo/http";
import { SITE_ORIGIN } from "@/lib/seo/catalogue";
export const dynamic = "force-dynamic";
export async function GET(request: Request) {
  const allowed = canIndexRequest(request);
  return new Response(allowed
    ? "User-agent: *\nAllow: /\nDisallow: /api/\nAllow: /api/media/catalogue\nSitemap: "+SITE_ORIGIN+"/sitemap.xml\n"
    : "User-agent: *\nDisallow: /\n",
    {headers:{"Content-Type":"text/plain; charset=utf-8","Cache-Control":"no-store",...(allowed?{}:{"X-Robots-Tag":"noindex, nofollow"})}});
}
