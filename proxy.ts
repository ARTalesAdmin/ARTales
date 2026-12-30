import { NextResponse, type NextRequest } from "next/server"
import { updateSession } from "@/lib/supabase/middleware"
import { hasAnalyticsConsent } from "@/lib/analyticsConsent"
import { abuseResponse, admissionRejection, entryHeaderRejection, entryPolicy, takeRequestAdmission } from "@/lib/abuseGuard"

export async function proxy(request: NextRequest) {
  // Public catalogue delivery is intentionally session-independent and cacheable.
  // Do not refresh cookies or attach a user-dependent Set-Cookie response.
  if (request.nextUrl.pathname==="/api/media/catalogue") return NextResponse.next()
  const policy=entryPolicy(request.nextUrl.pathname,request.method)
  if(policy){
    // Opt-out tracking must not even refresh a session or consume a budget.
    if(policy.rule==="analytics"&&!hasAnalyticsConsent(request.headers.get("cookie")??""))return NextResponse.json({ok:true},{headers:{"Cache-Control":"private, no-store"}})
    const rejected=entryHeaderRejection(policy,request.headers)??admissionRejection(takeRequestAdmission(policy.rule,request.headers))
    if(rejected)return abuseResponse(rejected)
    // The consented route itself resolves the session, if any, only after body validation.
    if(policy.rule==="analytics")return NextResponse.next()
  }
  return await updateSession(request)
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