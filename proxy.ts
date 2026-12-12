import { NextResponse, type NextRequest } from "next/server"
import { updateSession } from "@/lib/supabase/middleware"

export async function proxy(request: NextRequest) {
  // Public catalogue delivery is intentionally session-independent and cacheable.
  // Do not refresh cookies or attach a user-dependent Set-Cookie response.
  if (request.nextUrl.pathname==="/api/media/catalogue") return NextResponse.next()
  // Optional analytics has its own origin/preference boundary, no auth identity.
  if (request.nextUrl.pathname==="/api/analytics/consent" || request.nextUrl.pathname==="/api/analytics/page-view") return NextResponse.next()
  // Signed provider webhook has no customer session.
  if (request.nextUrl.pathname==="/api/webhooks/resend") return NextResponse.next()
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