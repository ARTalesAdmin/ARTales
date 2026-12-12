import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  ANALYTICS_NOTICE_VERSION, ANALYTICS_CHOICE_MAX_AGE, ANALYTICS_SESSION_MAX_AGE,
  encodeAnalyticsDecision, encodeAnalyticsSession, readAnalyticsDecision, readAnalyticsSession,
  isSameOriginAnalyticsPost, normalizeAnalyticsPath, parseAnalyticsChoice, parseAnalyticsPageView,
} from "../lib/analyticsConsent";
import { getAnalyticsCandidate, prepareConsentedPageView } from "../lib/analyticsIngest";

const now = Date.parse("2026-12-10T12:00:00Z");
const allowed = encodeAnalyticsDecision("allowed", now);
const denied = encodeAnalyticsDecision("necessary", now);
const sessionId = "22222222-2222-4222-8222-222222222222";
const laterId = "33333333-3333-4333-8333-333333333333";

test("explicit versioned choice; unknown, stale, future and malformed preferences fail closed", () => {
  assert.equal(parseAnalyticsChoice({ choice: "allowed", noticeVersion: ANALYTICS_NOTICE_VERSION }), "allowed");
  assert.equal(parseAnalyticsChoice({ choice: "necessary", noticeVersion: ANALYTICS_NOTICE_VERSION }), "necessary");
  for (const bad of [null, {}, { choice: true, noticeVersion: ANALYTICS_NOTICE_VERSION }, { choice: "allowed" },
      { choice: "allowed", noticeVersion: "old" }, { choice: "allowed", noticeVersion: ANALYTICS_NOTICE_VERSION, userId: "x" }]) {
    assert.equal(parseAnalyticsChoice(bad), null);
  }
  assert.equal(readAnalyticsDecision(allowed, now)?.choice, "allowed");
  assert.equal(readAnalyticsDecision(denied, now)?.choice, "necessary");
  for (const bad of [undefined, "yes", "old.allowed."+now, allowed+".extra", encodeAnalyticsDecision("allowed", now+1),
      encodeAnalyticsDecision("allowed", now-ANALYTICS_CHOICE_MAX_AGE*1000)]) {
    assert.equal(readAnalyticsDecision(bad, now), null);
  }
});

test("strict origin and fetch-site boundary", () => {
  const url = "https://artales.net/api/analytics/page-view";
  assert.ok(isSameOriginAnalyticsPost(url, "https://artales.net", "same-origin"));
  assert.ok(isSameOriginAnalyticsPost(url, "https://artales.net", null));
  for (const origin of [null, "null", "https://evil.example", "https://artales.net.evil.example", "http://artales.net"]) {
    assert.equal(isSameOriginAnalyticsPost(url, origin, "same-origin"), false);
  }
  assert.equal(isSameOriginAnalyticsPost(url, "https://artales.net", "cross-site"), false);
  assert.equal(isSameOriginAnalyticsPost(url, "https://artales.net", "same-site"), false);
});

test("allowlisted public paths and aliases only; no private, query, referrer, or arbitrary payload", () => {
  for (const path of ["/", "/gallery", "/collections", "/legal/privacy", "/work/pan", "/reader/pan", "/author/jm-barrie", "/collections/fairy-tales"]) {
    assert.equal(normalizeAnalyticsPath(path), path);
  }
  assert.equal(normalizeAnalyticsPath("/dilo/pan"), "/work/pan");
  assert.equal(normalizeAnalyticsPath("/galerie/volna-dila"), "/gallery");
  for (const path of ["/account", "/account/library", "/member/admin/dashboard", "/checkout/credits", "/auth/callback", "/invite/private-token",
      "/onboarding", "/reset-password", "/test", "/api/analytics/page-view", "/work/pan?email=x", "/reader/pan#note", "/work/a/b",
      "/work/%61", "/work/../account", "//evil.example", "https://artales.net/gallery", "/unknown", "/work/user@example.com"]) {
    assert.equal(normalizeAnalyticsPath(path), null, path);
  }
  assert.equal(parseAnalyticsPageView({ path: "/gallery", user_id: "x" }), null);
  assert.equal(parseAnalyticsPageView({ path: "/gallery", referrer: "x" }), null);
  assert.equal(parseAnalyticsPageView({ path: "/gallery", sessionId: sessionId }), null);
  assert.equal(getAnalyticsCandidate({ path: "/reader/pan" })?.eventType, "reader_open");
});

test("24h fixed session lifetime; no reuse after a changed decision", () => {
  const decision = readAnalyticsDecision(allowed, now)!;
  const token = encodeAnalyticsSession(sessionId, now);
  assert.equal(readAnalyticsSession(token, decision, now), sessionId);
  assert.equal(readAnalyticsSession(token, decision, now+ANALYTICS_SESSION_MAX_AGE*1000), null);
  assert.equal(readAnalyticsSession(token, { choice: "necessary", decidedAt: now }, now), null);
  assert.equal(readAnalyticsSession(token, { choice: "allowed", decidedAt: now+1 }, now+1), null);
  assert.equal(readAnalyticsSession("invalid", decision, now), null);
  assert.throws(() => encodeAnalyticsSession("user-id", now));
});

test("refusal or invalid page never reads optional ID, calls catalogue, or generates a session", async () => {
  const never = () => { throw new Error("Unexpected optional analytics access"); };
  for (const choiceCookie of [undefined, denied, "forged-invalid"]) {
    assert.equal(await prepareConsentedPageView({ choiceCookie, now, input: { path: "/work/pan" },
      sessionCookie: never, isPublicEntity: never, newSessionId: never }), null);
  }
  assert.equal(await prepareConsentedPageView({ choiceCookie: allowed, now, input: { path: "/account/library" },
    sessionCookie: never, isPublicEntity: never, newSessionId: never }), null);
  assert.equal(await prepareConsentedPageView({ choiceCookie: allowed, now, input: { path: "/work/private-token" },
    sessionCookie: never, isPublicEntity: async () => false, newSessionId: never }), null);
});

test("published entity proof, minimal database row, stable session and rotation", async () => {
  let checked = "";
  const event = await prepareConsentedPageView({ choiceCookie: allowed, now, input: { path: "/work/pan" },
    sessionCookie: () => undefined, isPublicEntity: async (type, slug) => { checked = type+":"+slug; return true; }, newSessionId: () => sessionId });
  assert.equal(checked, "work:pan");
  assert.deepEqual(event, { sessionId, newSession: true, row: {
    session_id: sessionId, user_id: null, path: "/work/pan", referrer: null, user_agent: null,
    environment: "public", event_type: "work_detail_view", entity_type: "work", entity_slug: "pan",
    metadata: { analytics_mode: "consented_v1", notice_version: ANALYTICS_NOTICE_VERSION },
  } });
  const existing = await prepareConsentedPageView({ choiceCookie: allowed, now: now+1000, input: { path: "/gallery" },
    sessionCookie: () => encodeAnalyticsSession(sessionId, now), isPublicEntity: async () => { throw new Error("No entity"); },
    newSessionId: () => { throw new Error("No rotation"); } });
  assert.equal(existing?.sessionId, sessionId);
  assert.equal(existing?.newSession, false);
  const rotated = await prepareConsentedPageView({ choiceCookie: allowed, now: now+ANALYTICS_SESSION_MAX_AGE*1000,
    input: { path: "/gallery" }, sessionCookie: () => encodeAnalyticsSession(sessionId, now),
    isPublicEntity: async () => false, newSessionId: () => laterId });
  assert.equal(rotated?.sessionId, laterId);
  assert.equal(rotated?.newSession, true);
});

test("source wiring: one root tracker, gated server, no account linkage or checkout redirect telemetry", () => {
  const read = (path: string) => readFileSync(new URL("../"+path, import.meta.url), "utf8");
  const tracker = read("components/analytics/PageViewTracker.tsx");
  assert.match(read("app/layout.tsx"), /<PageViewTracker locale=\{locale\}/);
  assert.doesNotMatch(read("components/public/PublicHeader.tsx"), /PageViewTracker/);
  assert.doesNotMatch(tracker, /localStorage\.(getItem|setItem)|location\.search|document\.referrer|sendBeacon/);
  assert.match(tracker, /status !== "allowed"/);
  const route = read("app/api/analytics/page-view/route.ts");
  assert.match(route, /if \(!getAllowedAnalyticsDecision\(choiceCookie, now\)\) return ignored\(\)/);
  assert.doesNotMatch(route, /auth\.getUser|user-agent|request\.headers\.get\("referer"\)/);
  assert.match(route, /\.eq\("status", "published"\)/);
  assert.match(route, /\.eq\("is_public_visible", true\)/);
  assert.match(read("lib/analyticsConsentServer.ts"), /httpOnly: true, secure: true, sameSite: "strict", path: "\/"/);
  assert.doesNotMatch(read("app/checkout/coming-soon/page.tsx"), /createPurchaseIntent|purchase_intents/);
});
