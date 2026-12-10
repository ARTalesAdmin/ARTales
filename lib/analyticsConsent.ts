/** Optional analytics only. No account identity, local tracking storage or
 * contract/marketing consent is represented by this browser preference. */
export const ANALYTICS_NOTICE_VERSION = "2026-12-10-v1";
export const ANALYTICS_CHOICE_COOKIE = "__Host-artales_analytics_choice";
export const ANALYTICS_SESSION_COOKIE = "__Host-artales_analytics_session";
export const ANALYTICS_CHOICE_MAX_AGE = 365 * 24 * 60 * 60;
export const ANALYTICS_SESSION_MAX_AGE = 24 * 60 * 60;
export type AnalyticsChoice = "allowed" | "necessary";
export type AnalyticsStatus = AnalyticsChoice | "undecided";
export type AnalyticsDecision = Readonly<{ choice: AnalyticsChoice; decidedAt: number }>;

function readTime(value: string, now: number, lifetime: number): number | null {
  if (!/^\d{1,15}$/.test(value) || !Number.isSafeInteger(now)) return null;
  const time = Number(value);
  return Number.isSafeInteger(time) && time > 0 && time <= now && now - time < lifetime * 1000 ? time : null;
}

export function readAnalyticsDecision(value: string | undefined, now: number): AnalyticsDecision | null {
  const parts = value?.split(".");
  if (!parts || parts.length !== 3 || parts[0] !== ANALYTICS_NOTICE_VERSION ||
      (parts[1] !== "allowed" && parts[1] !== "necessary")) return null;
  const decidedAt = readTime(parts[2], now, ANALYTICS_CHOICE_MAX_AGE);
  return decidedAt === null ? null : { choice: parts[1], decidedAt };
}

export function encodeAnalyticsDecision(choice: AnalyticsChoice, now: number): string {
  return [ANALYTICS_NOTICE_VERSION, choice, now].join(".");
}

const uuidV4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
export function isAnalyticsSessionId(id: string): boolean {
  return uuidV4.test(id);
}

export function readAnalyticsSession(value: string | undefined, decision: AnalyticsDecision, now: number): string | null {
  if (decision.choice !== "allowed") return null;
  const parts = value?.split(".");
  if (!parts || parts.length !== 3 || parts[0] !== ANALYTICS_NOTICE_VERSION || !isAnalyticsSessionId(parts[1])) return null;
  const issuedAt = readTime(parts[2], now, ANALYTICS_SESSION_MAX_AGE);
  return issuedAt !== null && issuedAt >= decision.decidedAt ? parts[1] : null;
}

export function encodeAnalyticsSession(id: string, now: number): string {
  if (!isAnalyticsSessionId(id)) throw new Error("Invalid analytics session ID");
  return [ANALYTICS_NOTICE_VERSION, id, now].join(".");
}

// Exact browser-origin check for the two write endpoints. This is not an
// authentication mechanism for arbitrary non-browser callers.
export function isSameOriginAnalyticsPost(url: string, origin: string | null, fetchSite: string | null): boolean {
  try {
    return origin !== null && origin === new URL(url).origin &&
      (fetchSite === null || fetchSite === "same-origin");
  } catch {
    return false;
  }
}

function exactObject(input: unknown, keys: readonly string[]): input is Record<string, unknown> {
  if (typeof input !== "object" || input === null || Array.isArray(input)) return false;
  const actual = Object.keys(input);
  return actual.length === keys.length && keys.every((key) => Object.prototype.hasOwnProperty.call(input, key));
}

export function parseAnalyticsChoice(input: unknown): AnalyticsChoice | null {
  if (!exactObject(input, ["choice", "noticeVersion"]) || input.noticeVersion !== ANALYTICS_NOTICE_VERSION) return null;
  return input.choice === "allowed" || input.choice === "necessary" ? input.choice : null;
}

const publicPaths = new Set([
  "/", "/gallery", "/authors", "/collections", "/credits", "/hall", "/roadmap",
  "/legal", "/legal/contact", "/legal/terms", "/legal/privacy", "/legal/editions",
]);
const aliases: Record<string, string> = {
  "/galerie": "/gallery", "/galerie/volna-dila": "/gallery", "/autori": "/authors",
  "/dilo": "/work", "/autor": "/author", "/kolekce": "/collections",
};

// Reject query, fragments, percent-encoded strings, private routes and
// arbitrary path segments. An entity slug must also be verified public by the
// server before it is stored; format alone is not proof of visibility.
export function normalizeAnalyticsPath(input: unknown): string | null {
  if (typeof input !== "string" || input.length > 200 ||
      !/^\/[a-z0-9\/-]*$/.test(input) || input.includes("//")) return null;
  const path = input.length > 1 ? input.replace(/\/$/, "") : input;
  const direct = aliases[path] ?? path;
  if (publicPaths.has(direct)) return direct;
  const match = /^\/(work|reader|author|collections|dilo|autor|kolekce)\/([a-z0-9][a-z0-9-]{0,119})$/.exec(path);
  if (!match) return null;
  return (aliases["/" + match[1]] ?? "/" + match[1]) + "/" + match[2];
}

export function parseAnalyticsPageView(input: unknown): string | null {
  return exactObject(input, ["path"]) ? normalizeAnalyticsPath(input.path) : null;
}
