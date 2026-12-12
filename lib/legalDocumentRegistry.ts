import { createHash } from "node:crypto";

/** Immutable server-side document snapshots. No activation, customer writes or
 *  public endpoints are provided here. Released copies must be appended, never
 *  regenerated from mutable draft text or from today's seller details. */
const kinds = [
  "terms", "consumer_rights", "privacy_notice", "credit_help",
  "analytics_notice", "digital_content_consent", "service_start_request",
] as const;
export type LegalDocumentKind = (typeof kinds)[number];
export type LegalDocumentLocale = "cs" | "en";
export type LegalDocumentParty = Readonly<{
  role: "merchant" | "controller";
  profileId: string;
}>;
export type LegalDocumentInput = Readonly<{
  id: string;
  revisionId: string;
  kind: LegalDocumentKind;
  locale: LegalDocumentLocale;
  status: "draft" | "released";
  effectiveAt: string | null;
  previousId: string | null;
  party: LegalDocumentParty | null;
  content: string;
  sha256: string;
}>;
export type LegalDocument = LegalDocumentInput;
export type LegalDocumentReference = Readonly<{ id: string; sha256: string }>;

export function hashLegalDocument(content: string): string {
  return createHash("sha256").update(content, "utf8").digest("hex");
}

function timestamp(value: string): number {
  const ms = Date.parse(value);
  if (!Number.isFinite(ms) || new Date(ms).toISOString() !== value) {
    throw new Error("Document time must be canonical UTC ISO");
  }
  return ms;
}

function expectedParty(kind: LegalDocumentKind): LegalDocumentParty["role"] | null {
  if (kind === "privacy_notice" || kind === "analytics_notice") return "controller";
  if (kind === "terms" || kind === "consumer_rights" ||
      kind === "digital_content_consent" || kind === "service_start_request") return "merchant";
  return null;
}

function assertLocale(locale: LegalDocumentLocale): void {
  if (locale !== "cs" && locale !== "en") throw new Error("Unknown document locale");
}

export function createLegalDocumentRegistry(inputs: readonly LegalDocumentInput[]) {
  const entries = new Map<string, LegalDocument>();
  const revisions = new Map<string, LegalDocument[]>();
  for (const entry of inputs) {
    assertLocale(entry.locale);
    if (!kinds.includes(entry.kind) || !/^[a-z0-9][a-z0-9-]{2,100}$/.test(entry.revisionId) ||
        entry.id !== entry.revisionId + ":" + entry.locale || entries.has(entry.id)) {
      throw new Error("Invalid or duplicate document identity");
    }
    if (entry.status !== "draft" && entry.status !== "released") {
      throw new Error("Unknown document status");
    }
    if (entry.status === "draft") {
      if (entry.effectiveAt !== null) throw new Error("Draft cannot have an effective date");
    } else {
      if (entry.effectiveAt === null) throw new Error("Released document needs an effective date");
      timestamp(entry.effectiveAt);
    }
    if (typeof entry.content !== "string" || !entry.content.trim() ||
        !/^[a-f0-9]{64}$/.test(entry.sha256) || hashLegalDocument(entry.content) !== entry.sha256) {
      throw new Error("Document content digest mismatch");
    }
    const role = expectedParty(entry.kind);
    if (entry.party && (entry.party.role !== role || !/^[a-z0-9][a-z0-9-]{2,100}$/.test(entry.party.profileId))) {
      throw new Error("Invalid document party");
    }
    if (entry.status === "released" && role && !entry.party) {
      throw new Error("Released document requires its applicable party profile");
    }
    const copy = Object.freeze({ ...entry, party: entry.party ? Object.freeze({ ...entry.party }) : null });
    entries.set(copy.id, copy);
    const group = revisions.get(copy.revisionId) ?? [];
    group.push(copy);
    revisions.set(copy.revisionId, group);
  }

  for (const group of revisions.values()) {
    const cs = group.find((d) => d.locale === "cs");
    const en = group.find((d) => d.locale === "en");
    if (group.length !== 2 || !cs || !en || cs.kind !== en.kind || cs.status !== en.status ||
        cs.effectiveAt !== en.effectiveAt || cs.party?.role !== en.party?.role ||
        cs.party?.profileId !== en.party?.profileId ||
        (cs.previousId === null) !== (en.previousId === null)) {
      throw new Error("Document revision needs a consistent CS/EN pair");
    }
    if (cs.previousId !== null && en.previousId !== null) {
      const priorCs = entries.get(cs.previousId);
      const priorEn = entries.get(en.previousId);
      if (!priorCs || !priorEn || priorCs.revisionId !== priorEn.revisionId ||
          priorCs.locale !== "cs" || priorEn.locale !== "en" || priorCs.kind !== cs.kind ||
          priorEn.kind !== en.kind || priorCs.revisionId === cs.revisionId) {
        throw new Error("Invalid document predecessor pair");
      }
    }
  }

  for (const entry of entries.values()) {
    const seen = new Set([entry.id]);
    let previous = entry.previousId;
    while (previous !== null) {
      const prior = entries.get(previous);
      if (!prior || seen.has(previous)) throw new Error("Invalid document predecessor chain");
      seen.add(previous);
      previous = prior.previousId;
    }
  }

  function releases(kind: LegalDocumentKind, locale: LegalDocumentLocale): LegalDocument[] {
    return [...entries.values()].filter((d) => d.kind === kind && d.locale === locale && d.status === "released")
      .sort((a, b) => timestamp(a.effectiveAt!) - timestamp(b.effectiveAt!));
  }

  // Every released successor must point to the preceding released version.
  // Drafts can never silently displace, or masquerade as, a released version.
  for (const kind of kinds) {
    for (const locale of ["cs", "en"] as const) {
      let prior: LegalDocument | undefined;
      for (const entry of releases(kind, locale)) {
        if (entry.previousId !== (prior?.id ?? null) ||
            (prior && timestamp(entry.effectiveAt!) <= timestamp(prior.effectiveAt!))) {
          throw new Error("Invalid released document sequence");
        }
        prior = entry;
      }
    }
  }

  function getForInternalReview(id: string, locale: LegalDocumentLocale): LegalDocument {
    assertLocale(locale);
    const document = entries.get(id);
    if (!document || document.locale !== locale) throw new Error("Unknown document version or locale");
    return document;
  }

  function resolveReleased(id: string, locale: LegalDocumentLocale, at: string): LegalDocument {
    const now = timestamp(at);
    const document = getForInternalReview(id, locale);
    if (document.status !== "released" || document.effectiveAt === null || timestamp(document.effectiveAt) > now) {
      throw new Error("Document is not effective");
    }
    return document;
  }

  function resolveCurrent(kind: LegalDocumentKind, locale: LegalDocumentLocale, at: string): LegalDocument {
    assertLocale(locale);
    const now = timestamp(at);
    const eligible = releases(kind, locale).filter((d) => timestamp(d.effectiveAt!) <= now);
    const document = eligible[eligible.length - 1];
    if (!document) throw new Error("No effective document version");
    return document;
  }

  function verifyCurrentReference(kind: LegalDocumentKind, locale: LegalDocumentLocale, at: string,
    reference: LegalDocumentReference): LegalDocument {
    const document = resolveCurrent(kind, locale, at);
    if (document.id !== reference.id || document.sha256 !== reference.sha256) {
      throw new Error("Stale or mismatched document reference");
    }
    return document;
  }

  return Object.freeze({ getForInternalReview, resolveReleased, resolveCurrent, verifyCurrentReference });
}

export type LegalDocumentRegistry = ReturnType<typeof createLegalDocumentRegistry>;
