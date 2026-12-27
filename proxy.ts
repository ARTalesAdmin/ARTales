import { NextResponse, type NextRequest } from "next/server"
import { updateSession } from "@/lib/supabase/middleware"

export async function proxy(request: NextRequest) {
  // Public catalogue delivery is intentionally session-independent and cacheable.
  // Do not refresh cookies or attach a user-dependent Set-Cookie response.
  if (request.nextUrl.pathname==="/api/media/catalogue") return NextResponse.next()
  // Signed Resend webhook is authenticated by raw-body HMAC, not a browser session.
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