# ARTales B1/B2 — content boundary candidate (2026-12-01)

Status: isolated source candidate; NOT production authorization. Base main `3d7fde8f4f80dbb688d111f4da3a58950559b5e2`. Production ledger last observed 36 / `20261130084352`.

## Findings (catalogue/ACL evidence, no production data contents extracted)
- 50 published works, 14 drafts, 1 archived. 50 published legacy text values, 49 published block arrays, 1 published semantic release, 227 batches associated with published works (306 total / 54 works). A published work has a populated internal edition note.
- Row visibility alone does not distinguish metadata and raw literary/editorial data. Current table SELECT grants allow anon/authenticated to query legacy content and all fields on published work rows; public batch and semantic publication SELECT policies expose full source payloads. Typography terms have an explicit anon column grant.
- No current public views/materialized views observed and no Realtime publication of the four targeted tables observed in production catalogue. Candidate/legal/semantic working tables have existing active staff RLS, not broad anonymous SELECT. No blind RLS overhaul.
- Raw snapshots and source archive buckets are private. The public image bucket contains 188 objects (79 author, 24 collection, 85 work paths); public visibility of prepublication/inline assets remains B2 Storage follow-up. Object paths cannot be reliably classified by joining the second segment to the work UUID; do not infer publication state from paths. No asset move, deletion, bucket conversion, or image renderer change in this candidate.

## Selected boundary
- Keep the existing tables and RLS; explicit public/shared-role work catalogue SELECT allowlist; deny direct content, content_blocks, cover_image_request, isbn_note and edition_note_internal even for the common authenticated SQL role.
- Public reader and internal editor use guarded server delivery. Full reader preserves active staff/member and existing direct entitlement/library membership semantics. Editor/admin checks remain independent and session scoped for writes. Preview source projection strips internal block fields, semantic heading subtrees and unrelated typography terms; no new content copy, economic system or pagination engine. Published source is loaded by the server, not from a browser API granting raw text.
- Existing editor/admin RLS continues controlling draft access and content batch writes; original semantic publication restriction to published rows is preserved for staff; raw archive and release registry are not public display data. Preserve service/owner execution. Role and entitlement checks are server-side, not a DRM guarantee.
- SQL candidate currently lives ONLY under tests/db for synthetic exact-candidate validation; use existing pinned CLI-generated filename evidence to promote it to canonical supabase/migrations after PASS, not a parallel migration runner.

## Deployment and acceptance
- High risk. Deploy compatible app FIRST, verify catalogue, old and semantic preview/full, guest/no entitlement/active reader/unlocked/library member/active staff and internal editor reads and writes. Verify all app call sites against allowlist (CI inventory).
- Confirm backups and no auto SQL coupling, exact source merge approval, separate canonical PLAN/APPLY, independent catalogue/ACL/ledger readback and production smoke. No SQL production mutation or source merge authorized.
- Rollback before DB cutover: standard app revert; after cutover, do NOT blindly revert to pre-boundary app. Forward-compatible fix preferred. Any restoration of public raw grants would reopen exposure and needs explicit risk decision.
- Open: authenticated browser end-to-end testing, storage publication boundary, precise PostgREST integration coverage, broader internal workflow IDs on published rows, cache verification, very large single semantic preview unit. Public content protection cannot prevent copying already authorized display.
- Business decisions: retain AT credits, QR/SEPA only bootstrap; improve shared economic core before selecting/implementing payment gateway. Analytics: date filters and comparable cohorts, historical evidence; later consent-aware lifecycle messaging (not a large marketing detour). SEO and acquisition remain priorities; no implementation here.
