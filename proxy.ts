import { NextResponse, type NextRequest } from "next/server"
import { updateSession } from "@/lib/supabase/middleware"
import { CATALOGUE_LOCALE_HEADER, explicitCatalogueLocale, isIndexablePath, productionIndexing } from "@/lib/seo/catalogue"

export async function proxy(request: NextRequest) {
  const path=request.nextUrl.pathname;
  const production=productionIndexing(request.headers.get("host"),process.env.VERCEL_ENV);
  if (production && request.nextUrl.pathname==="/api/media/catalogue") return NextResponse.next()
  // Public sitemap files stay at the root URL level, even though the handler is grouped.
  const shard=/^\/sitemap-(pages|works|authors|collections)-([1-9]\d{0,6})\.xml$/.exec(path);
  if (shard) {
    const target=request.nextUrl.clone();
    target.pathname="/sitemaps/"+shard[1]+"/"+shard[2]+".xml";
    const response=NextResponse.rewrite(target);
    if (!production) response.headers.set("X-Robots-Tag","noindex, nofollow");
    return response;
  }
  // Public SEO/media endpoints are session-independent; never refresh auth cookies.
  if (path==="/robots.txt" || path==="/sitemap.xml" || path.startsWith("/sitemaps/") || path==="/api/media/catalogue") {
    const response=NextResponse.next();
    if (!production) response.headers.set("X-Robots-Tag","noindex, nofollow");
    return response;
  }
  // Ignore any caller-supplied locale header. Only exact catalogue URLs may override the UI locale.
  request.headers.delete(CATALOGUE_LOCALE_HEADER);
  const locale=explicitCatalogueLocale(path,request.nextUrl.searchParams.getAll("lang"));
  if (locale) request.headers.set(CATALOGUE_LOCALE_HEADER,locale);
  const response=await updateSession(request);
  if (!production || !isIndexablePath(path)) response.headers.set("X-Robots-Tag","noindex, nofollow");
  return response;
}

export const config = {
  matcher: [
    /*
     * Match all request paths except for:
     * - _next/static
     * - _next/image
     * - favicon.ico
     * - images and other common assets
     */
    "/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)",
  ],
}