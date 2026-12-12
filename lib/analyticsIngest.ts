import { classifyPageView } from "./analytics";
import {
  ANALYTICS_NOTICE_VERSION, isAnalyticsSessionId, normalizeAnalyticsPath,
  parseAnalyticsPageView, readAnalyticsDecision, readAnalyticsSession,
  type AnalyticsDecision,
} from "./analyticsConsent";

export type AnalyticsPublicEntity = "work" | "author" | "collection";
export type AnalyticsCandidate = Readonly<{
  path: string;
  environment: "public" | "reader";
  eventType: "page_view" | "work_detail_view" | "reader_open";
  entityType: AnalyticsPublicEntity | null;
  entitySlug: string | null;
}>;

export function getAnalyticsCandidate(input: unknown): AnalyticsCandidate | null {
  const path = parseAnalyticsPageView(input);
  if (!path || normalizeAnalyticsPath(path) !== path) return null;
  const view = classifyPageView(path);
  if ((view.environment !== "public" && view.environment !== "reader") ||
      (view.eventType !== "page_view" && view.eventType !== "work_detail_view" && view.eventType !== "reader_open") ||
      (view.entityType !== null && view.entityType !== "work" && view.entityType !== "author" && view.entityType !== "collection") ||
      Boolean(view.entityType) !== Boolean(view.entitySlug)) return null;
  return { path, environment: view.environment, eventType: view.eventType,
    entityType: view.entityType, entitySlug: view.entitySlug };
}

export function getAllowedAnalyticsDecision(cookie: string | undefined, now: number): AnalyticsDecision | null {
  const decision = readAnalyticsDecision(cookie, now);
  return decision?.choice === "allowed" ? decision : null;
}

export async function prepareConsentedPageView(options: {
  choiceCookie: string | undefined;
  sessionCookie: () => string | undefined;
  now: number;
  input: unknown;
  isPublicEntity: (type: AnalyticsPublicEntity, slug: string) => Promise<boolean>;
  newSessionId: () => string;
}) {
  const decision = getAllowedAnalyticsDecision(options.choiceCookie, options.now);
  if (!decision) return null;
  const candidate = getAnalyticsCandidate(options.input);
  if (!candidate) return null;
  if (candidate.entityType && candidate.entitySlug &&
      !await options.isPublicEntity(candidate.entityType, candidate.entitySlug)) return null;

  // Access to the optional session is itself gated by an allowed decision.
  const existingId = readAnalyticsSession(options.sessionCookie(), decision, options.now);
  const sessionId = existingId ?? options.newSessionId();
  if (!isAnalyticsSessionId(sessionId)) throw new Error("Invalid analytics session");
  return {
    sessionId,
    newSession: existingId === null,
    row: {
      session_id: sessionId,
      user_id: null,
      path: candidate.path,
      referrer: null,
      user_agent: null,
      environment: candidate.environment,
      event_type: candidate.eventType,
      entity_type: candidate.entityType,
      entity_slug: candidate.entitySlug,
      // Do not store the precise choice timestamp in events: it could link
      // sessions across rotations. This marker is not a historical consent archive.
      metadata: { analytics_mode: "consented_v1", notice_version: ANALYTICS_NOTICE_VERSION },
    },
  };
}
