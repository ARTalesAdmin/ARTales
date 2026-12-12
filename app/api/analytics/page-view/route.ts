import { randomUUID } from "node:crypto";
import { NextResponse, type NextRequest } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { ANALYTICS_CHOICE_COOKIE, ANALYTICS_SESSION_COOKIE } from "@/lib/analyticsConsent";
import { getAllowedAnalyticsDecision, prepareConsentedPageView } from "@/lib/analyticsIngest";
import { analyticsNoStore, readSmallAnalyticsJson, setAnalyticsSession, validAnalyticsPost } from "@/lib/analyticsConsentServer";

export const dynamic = "force-dynamic";

function ignored() { return new NextResponse(null, { status: 204, headers: analyticsNoStore }); }

export async function POST(request: NextRequest) {
  try {
    if (!validAnalyticsPost(request)) return ignored();
    const now = Date.now();
    const choiceCookie = request.cookies.get(ANALYTICS_CHOICE_COOKIE)?.value;
    // Refusal/absence must stop before parsing the event, reading the optional
    // session or creating any database client.
    if (!getAllowedAnalyticsDecision(choiceCookie, now)) return ignored();
    const input = await readSmallAnalyticsJson(request);
    let admin: ReturnType<typeof createAdminClient> | undefined;
    const db = () => admin ??= createAdminClient();
    const event = await prepareConsentedPageView({
      choiceCookie, now, input,
      sessionCookie: () => request.cookies.get(ANALYTICS_SESSION_COOKIE)?.value,
      newSessionId: randomUUID,
      isPublicEntity: async (type, slug) => {
        if (type === "work") {
          const { data, error } = await db().from("works").select("slug")
            .eq("slug", slug).eq("status", "published").maybeSingle();
          return !error && data?.slug === slug;
        }
        const table = type === "author" ? "authors" : "collections";
        const { data, error } = await db().from(table).select("slug")
          .eq("slug", slug).eq("is_public_visible", true).maybeSingle();
        return !error && data?.slug === slug;
      },
    });
    if (!event) return ignored();
    const { error } = await db().from("page_views").insert(event.row);
    if (error) {
      // Do not log event payload, cookies, user IDs or raw provider errors.
      console.warn("Optional page view insert failed");
      return ignored();
    }
    const response = ignored();
    if (event.newSession) setAnalyticsSession(response, event.sessionId, now);
    return response;
  } catch {
    console.warn("Optional page view unavailable");
    return ignored();
  }
}
