import { NextResponse, type NextRequest } from "next/server";
import { ANALYTICS_CHOICE_COOKIE, parseAnalyticsChoice, readAnalyticsDecision } from "@/lib/analyticsConsent";
import { analyticsNoStore, readSmallAnalyticsJson, setAnalyticsDecision, validAnalyticsPost } from "@/lib/analyticsConsentServer";

export const dynamic = "force-dynamic";

export function GET(request: NextRequest) {
  const decision = readAnalyticsDecision(request.cookies.get(ANALYTICS_CHOICE_COOKIE)?.value, Date.now());
  return NextResponse.json({ choice: decision?.choice ?? "undecided" }, { headers: analyticsNoStore });
}

export async function POST(request: NextRequest) {
  if (!validAnalyticsPost(request)) {
    return NextResponse.json({ ok: false }, { status: 403, headers: analyticsNoStore });
  }
  const choice = parseAnalyticsChoice(await readSmallAnalyticsJson(request));
  if (!choice) return NextResponse.json({ ok: false }, { status: 400, headers: analyticsNoStore });
  const response = NextResponse.json({ ok: true, choice }, { headers: analyticsNoStore });
  setAnalyticsDecision(response, choice, Date.now());
  return response;
}
