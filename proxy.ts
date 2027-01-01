import { NextResponse, type NextRequest } from "next/server"
import { updateSession } from "@/lib/supabase/middleware"
import { hasAnalyticsConsent } from "@/lib/analyticsConsent"
import { abuseResponse, admissionRejection, entryHeaderRejection, entryPolicy, takeRequestAdmission } from "@/lib/abuseGuard"
import { CATALOGUE_LOCALE_HEADER, explicitCatalogueLocale, isIndexablePath, productionIndexing } from "@/lib/seo/catalogue"

export async function proxy(request: NextRequest) {
  const path=request.nextUrl.pathname;
  const production=productionIndexing(request.headers.get("host"),process.env.VERCEL_ENV);
  // Public catalogue media on the canonical production host keeps its original cache/session semantics.
  if (production && request.nextUrl.pathname==="/api/media/catalogue") return NextResponse.next()
  // Public SEO/media endpoints are session-independent; never refresh auth cookies.
  // Next's internal rewrite handles root sitemap files without changing the request host.
  const shard=/^\/sitemap-(pages|works|authors|collections)-([1-9]\d{0,6})\.xml$/.test(path);
  if (shard || path==="/robots.txt" || path==="/sitemap.xml" || path.startsWith("/sitemaps/") || path==="/api/media/catalogue") {
    const response=NextResponse.next();
    if (!production) response.headers.set("X-Robots-Tag","noindex, nofollow");
    return response;
  }

  // Ignore any caller-supplied locale header. Only exact catalogue URLs may override the UI locale.
  request.headers.delete(CATALOGUE_LOCALE_HEADER);
  const locale=explicitCatalogueLocale(path,request.nextUrl.searchParams.getAll("lang"));
  if (locale) request.headers.set(CATALOGUE_LOCALE_HEADER,locale);

  const withIndexPolicy=(response:Response)=>{
    if (!production || !isIndexablePath(path)) response.headers.set("X-Robots-Tag","noindex, nofollow");
    return response;
  };

  // A4: opt-out and request admission must remain before any session refresh.
  const policy=entryPolicy(path,request.method);
  if(policy){
    if(policy.rule==="analytics"&&!hasAnalyticsConsent(request.headers.get("cookie")??""))
      return withIndexPolicy(NextResponse.json({ok:true},{headers:{"Cache-Control":"private, no-store"}}));
    const rejected=entryHeaderRejection(policy,request.headers)??admissionRejection(takeRequestAdmission(policy.rule,request.headers));
    if(rejected)return withIndexPolicy(abuseResponse(rejected));
    // The consented route itself resolves the session, if any, only after body validation.
    if(policy.rule==="analytics")return withIndexPolicy(NextResponse.next());
  }
  return withIndexPolicy(await updateSession(request));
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
