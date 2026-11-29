import { NextResponse, type NextRequest } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { ensureProfileForUser } from "@/lib/profileSync";

function safeNext(value: string | null) {
  return value && value.startsWith("/") && !value.startsWith("//") &&
    !value.includes("\\") && !/[\x00-\x1f\x7f]/.test(value) ? value : "/account";
}

export async function GET(request: NextRequest) {
  const requestUrl = new URL(request.url);
  const code = requestUrl.searchParams.get("code");
  const next = safeNext(requestUrl.searchParams.get("next"));

  if (code) {
    const supabase = await createClient();
    const { data, error } = await supabase.auth.exchangeCodeForSession(code);

    if (error) {
      console.error("Auth callback exchange failed:", error);
      return NextResponse.redirect(new URL("/login?error=auth_callback", request.url));
    }

    // Password recovery keeps its existing dedicated path; normal confirmed
    // authentication callbacks synchronize identity before accessing the app.
    if (new URL(next, request.url).pathname !== "/reset-password") {
      if (!data.user?.id || !data.session) {
        return NextResponse.redirect(new URL("/login?error=auth_callback", request.url));
      }
      const ensured = await ensureProfileForUser(supabase, data.user.id);
      if (!ensured.ok || !ensured.profile) {
        await supabase.auth.signOut();
        const reason = ensured.reason === "inactive" ? "inactive" : "profile_save";
        return NextResponse.redirect(new URL("/login?error=" + reason, request.url));
      }
    }
  }

  return NextResponse.redirect(new URL(next, request.url));
}
