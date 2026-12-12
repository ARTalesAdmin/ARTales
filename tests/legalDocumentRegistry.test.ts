import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createLegalDocumentRegistry, hashLegalDocument, type LegalDocumentInput, type LegalDocumentLocale } from "../lib/legalDocumentRegistry";
import { draftLegalDocumentRegistry } from "../lib/legalDocumentDrafts";

const t1 = "2027-01-01T00:00:00.000Z";
const t2 = "2027-02-01T00:00:00.000Z";
const reviewAt = "2026-12-10T00:00:00.000Z";

const sources = [
  {"kind":"terms","revisionId":"artales-terms-v1-draft-20261209","path":"docs/ARTALES_C3_TERMS_V1_DRAFT_20261209.md","cs":"ARTales — podmínky užití a obchodní podmínky","en":"ARTales — Terms of use and sale"},
  {"kind":"consumer_rights","revisionId":"artales-consumer-rights-v1-draft-20261209","path":"docs/ARTALES_C3_CONSUMER_RIGHTS_V1_DRAFT_20261209.md","cs":"ARTales — odstoupení a reklamace","en":"ARTales — Withdrawal and complaints"},
  {"kind":"privacy_notice","revisionId":"artales-privacy-v1-draft-20261209","path":"docs/ARTALES_C3_PRIVACY_V1_DRAFT_20261209.md","cs":"ARTales — ochrana osobních údajů","en":"ARTales — Privacy notice"},
  {"kind":"credit_help","revisionId":"artales-credit-help-v1-draft-20261209","path":"docs/ARTALES_C3_CREDIT_HELP_V1_DRAFT_20261209.md","cs":"ARTales — AT a členství","en":"ARTales — AT and membership"},
] as const;

function expectedCustomerCopy(raw: string, locale: LegalDocumentLocale, title: string) {
  const cs = /^## CS(?: — návrh zákaznického znění)?\n/m.exec(raw);
  const en = /^## EN(?: — proposed customer text)?\n/m.exec(raw);
  assert.ok(cs && en && cs.index < en.index);
  const internal = raw.indexOf("\n## Internal", en.index);
  const body = (locale === "cs"
    ? raw.slice(cs.index + cs[0].length, en.index)
    : raw.slice(en.index + en[0].length, internal < 0 ? undefined : internal))
    .replace(/^\n+|\n+$/g, "");
  return "# " + title + "\n\n" + body + "\n";
}

test("all eight draft snapshots match exact customer copy, pinned digest and locale", () => {
  for (const source of sources) {
    const raw = readFileSync(new URL("../" + source.path, import.meta.url), "utf8");
    for (const locale of ["cs", "en"] as const) {
      const id = source.revisionId + ":" + locale;
      const snapshot = draftLegalDocumentRegistry.getForInternalReview(id, locale);
      assert.equal(snapshot.content, expectedCustomerCopy(raw, locale, source[locale]));
      assert.equal(snapshot.sha256, hashLegalDocument(snapshot.content));
      assert.equal(snapshot.kind, source.kind);
      assert.equal(snapshot.status, "draft");
      assert.equal(snapshot.effectiveAt, null);
      assert.ok(Object.isFrozen(snapshot));
      if (snapshot.party) assert.ok(Object.isFrozen(snapshot.party));
      if (source.kind === "privacy_notice") assert.equal(snapshot.party, null);
      assert.throws(() => draftLegalDocumentRegistry.resolveReleased(id, locale, t2), /not effective/);
      assert.throws(() => draftLegalDocumentRegistry.resolveCurrent(source.kind, locale, t2), /No effective/);
    }
  }
});

function pair(revisionId: string, effectiveAt: string, predecessor: string | null = null, profileId = "seller-one"): LegalDocumentInput[] {
  return (["cs", "en"] as const).map((locale) => {
    const content = "# " + revisionId + " " + locale + " " + profileId + "\n";
    return { id: revisionId + ":" + locale, revisionId, kind: "terms", locale,
      status: "released", effectiveAt, previousId: predecessor ? predecessor + ":" + locale : null,
      party: { role: "merchant", profileId }, content, sha256: hashLegalDocument(content) };
  });
}
const v1 = pair("terms-test-v1", t1);
const v2 = pair("terms-test-v2", t2, "terms-test-v1", "seller-two");

test("exact UTF-8 hashing, including whitespace and accents", () => {
  assert.equal(hashLegalDocument("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  assert.notEqual(hashLegalDocument("čtení\n"), hashLegalDocument("čtení"));
  assert.notEqual(hashLegalDocument("čtení"), hashLegalDocument("cteni"));
});

test("current selection respects effective time, historical copy retains original seller and content", () => {
  const registry = createLegalDocumentRegistry([...v2, ...v1]);
  assert.throws(() => registry.resolveCurrent("terms", "cs", reviewAt), /No effective/);
  assert.equal(registry.resolveCurrent("terms", "cs", t1).id, v1[0].id);
  assert.equal(registry.resolveCurrent("terms", "cs", t2).id, v2[0].id);
  const historical = registry.resolveReleased(v1[0].id, "cs", t2);
  assert.equal(historical.content, v1[0].content);
  assert.equal(historical.party?.profileId, "seller-one");
  assert.equal(registry.resolveCurrent("terms", "cs", t2).party?.profileId, "seller-two");
  assert.throws(() => registry.resolveReleased(v2[0].id, "cs", t1), /not effective/);
  assert.throws(() => registry.resolveReleased(v1[0].id, "en", t2), /locale/);
  assert.throws(() => registry.resolveReleased("missing:cs", "cs", t2), /Unknown/);
});

test("reference verification rejects stale version, wrong locale and wrong digest", () => {
  const registry = createLegalDocumentRegistry([...v1, ...v2]);
  assert.equal(registry.verifyCurrentReference("terms", "cs", t2, v2[0]).id, v2[0].id);
  assert.throws(() => registry.verifyCurrentReference("terms", "cs", t2, v1[0]), /Stale/);
  assert.throws(() => registry.verifyCurrentReference("terms", "cs", t2, v2[1]), /Stale/);
  assert.throws(() => registry.verifyCurrentReference("terms", "cs", t2, { id: v2[0].id, sha256: v1[0].sha256 }), /Stale/);
});

test("registry rejects corrupted content, duplicates and unpaired or inconsistent revisions", () => {
  assert.throws(() => createLegalDocumentRegistry([{ ...v1[0], content: v1[0].content + "!" }, v1[1]]), /digest/);
  assert.throws(() => createLegalDocumentRegistry([...v1, v1[0]]), /duplicate/);
  assert.throws(() => createLegalDocumentRegistry([v1[0]]), /CS\/EN pair/);
  assert.throws(() => createLegalDocumentRegistry([v1[0], { ...v1[1], effectiveAt: t2 }]), /CS\/EN pair/);
  assert.throws(() => createLegalDocumentRegistry([v1[0], { ...v1[1], party: { role: "merchant", profileId: "seller-two" } }]), /CS\/EN pair/);
  assert.throws(() => createLegalDocumentRegistry(v1.map((d) => ({ ...d, status: "draft" }))), /Draft/);
  assert.throws(() => createLegalDocumentRegistry(v1.map((d) => ({ ...d, effectiveAt: null }))), /effective date/);
  assert.throws(() => createLegalDocumentRegistry(v1.map((d) => ({ ...d, effectiveAt: "2027-01-01" }))), /UTC ISO/);
  assert.throws(() => createLegalDocumentRegistry(v1.map((d) => ({ ...d, party: null }))), /party profile/);
  assert.throws(() => createLegalDocumentRegistry(v1.map((d) => ({ ...d, kind: "privacy_notice" }))), /Invalid document party/);
});

test("released successor must be chronological, paired and linked to prior release", () => {
  assert.throws(() => createLegalDocumentRegistry(v2), /predecessor/);
  assert.throws(() => createLegalDocumentRegistry([...v1, ...pair("terms-test-v2", t2)]), /sequence/);
  assert.throws(() => createLegalDocumentRegistry([...v1, ...pair("terms-test-v2", t1, "terms-test-v1")]), /sequence/);
  const draft = v1.map((d) => ({ ...d, status: "draft" as const, effectiveAt: null }));
  assert.throws(() => createLegalDocumentRegistry([...draft, ...v2]), /sequence/);
});

test("returned snapshots do not change when caller mutates input", () => {
  const mutable = pair("terms-mutable-v1", t1).map((d) => ({ ...d, party: { role: "merchant" as const, profileId: "seller-one" } }));
  const registry = createLegalDocumentRegistry(mutable);
  const old = registry.resolveReleased(mutable[0].id, "cs", t1);
  mutable[0].content = "changed";
  mutable[0].party.profileId = "seller-two";
  assert.notEqual(old.content, mutable[0].content);
  assert.equal(old.party?.profileId, "seller-one");
  assert.ok(Object.isFrozen(old) && Object.isFrozen(old.party));
});
