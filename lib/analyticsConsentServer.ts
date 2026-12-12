import type { NextRequest, NextResponse } from "next/server";
import { ANALYTICS_CHOICE_COOKIE, ANALYTICS_CHOICE_MAX_AGE, ANALYTICS_SESSION_COOKIE,
  ANALYTICS_SESSION_MAX_AGE, encodeAnalyticsDecision, encodeAnalyticsSession,
  isSameOriginAnalyticsPost, type AnalyticsChoice } from "./analyticsConsent";

const cookieOptions = { httpOnly: true, secure: true, sameSite: "strict", path: "/" } as const;

export const analyticsNoStore = { "Cache-Control": "private, no-store" } as const;

export function validAnalyticsPost(request: NextRequest): boolean {
  return isSameOriginAnalyticsPost(request.url, request.headers.get("origin"), request.headers.get("sec-fetch-site")) &&
    request.headers.get("content-type")?.split(";")[0].trim().toLowerCase() === "application/json";
}

export async function readSmallAnalyticsJson(request: NextRequest): Promise<unknown> {
  const maxBytes = 1024;
  const length = request.headers.get("content-length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > maxBytes)) return null;
  const reader = request.body?.getReader();
  if (!reader) return null;
  try {
    const decoder = new TextDecoder("utf-8", { fatal: true });
    let text = "", bytes = 0;
    for (;;) {
      const part = await reader.read();
      if (part.done) break;
      bytes += part.value.byteLength;
      if (bytes > maxBytes) { await reader.cancel(); return null; }
      text += decoder.decode(part.value, { stream: true });
    }
    text += decoder.decode();
    return JSON.parse(text);
  } catch {
    return null;
  } finally {
    reader.releaseLock();
  }
}

export function setAnalyticsDecision(response: NextResponse, choice: AnalyticsChoice, now: number): void {
  response.cookies.set(ANALYTICS_CHOICE_COOKIE, encodeAnalyticsDecision(choice, now),
    { ...cookieOptions, maxAge: ANALYTICS_CHOICE_MAX_AGE });
  // Every explicit change starts a new session boundary. On refusal/withdrawal
  // no optional identifier remains. The choice cookie only remembers the choice.
  response.cookies.set(ANALYTICS_SESSION_COOKIE, "", { ...cookieOptions, maxAge: 0 });
}

export function setAnalyticsSession(response: NextResponse, id: string, now: number): void {
  response.cookies.set(ANALYTICS_SESSION_COOKIE, encodeAnalyticsSession(id, now),
    { ...cookieOptions, maxAge: ANALYTICS_SESSION_MAX_AGE });
}
