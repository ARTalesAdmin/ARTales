# ARTales C3 — commercial policy and release readiness brief
2026-12-09. Current work is draft PR #394 against main; no production authorization.
 
## Verified baseline and boundary
Exact f322e5ac59023abefb1b17704de1cd9c5229bac1: economic 48296310715, identity 48296310739, editorial 48296310666 all PASS. Final elapsed loss hardening on successor HEAD pending CI. C1, C2, C4a/b primary paths implemented as isolated candidates. CI is not evidence of live Supabase compatibility, real user journeys or legal compliance.
 
## C3 scope (proposal, not legal conclusion)
- Inventory current Czech/English published terms, checkout, privacy, withdrawal and complaint flows; identify actual seller, markets/currency, digital service/content promises, consent and evidence versioning.
- Review applicable Czech/EU consumer law and obligations using current primary sources; distinguish immediate digital content vs time-based digital service, contract withdrawal vs payment failure, fraud and merchant error. Do not equate 14-day customer-care review with statutory withdrawal. Obtain qualified review where needed before final terms/activation.
- Map owner-approved manual 14-calendar-day review to verified notice event, optional reminder, task and documented delivery/failed contact; no automated revocation or debt. Record email attestation separately from delivery. Resolve absent response only through approved documented process.
- Explicit decision gates: unused expired member allowance (retain/review/debit; no blanket rule); combined elapsed and active/direct-book claims, repeated/disputed source chain, refunds/overpayment/rounding, fraud, goodwill. Manual review remains default. No legal formula or cash movement assumed.
- Define how customer explicitly requests/accepts remedy; consent version and current snapshot, language choice; show plain CS/EN text. Keep commercial loss, correction, replacement cash and goodwill distinct.
 
## C6 handoff
Aggregate original confirmed cash, corrected/failed receipts, verified replacement payments and actual refunds by period/currency and evidence IDs. Distinguish paid AT from promo, returned original-source AT, reversal, consumed benefit, accepted commercial loss in AT and goodwill; never label AT values as actual cash/accounting loss. Reconcile all sources and immutable event chain. Review tax/accounting and EET separately as applicable. No double-counting of original and replacement.
 
## C5 handoff
Gateway provider choice and current terms/pricing separately, authenticated server verified webhooks, idempotency, exact currency/amount/order binding, retry/reconciliation, sandbox before activation; no new issuance on replacement. Manual QR transition requires explicit owner decision. No provider contract, env or deployment now.
 
## Release gates — all still open
Fresh main/branch diff and exact-head CI; inspect live schema/RLS/function ACLs/storage policies and actual writer/reader paths, migration inventory and historical ledger provenance; compatible migration order with older live app and tested backup/restore; explicit authorization to create canonical migrations, isolated production-shaped plan then separate apply authorization; authenticated preview/smoke for reader/editor/admin and CS/EN, inaccessible content/media, Inbox counts, wallet, payments and membership; independently authorize exact merge and deploy; post-release check and rollback (no destructive rollback of immutable ledger; forward corrections). No production calls or mutations in this checkpoint.

## C3.0 checkpoint
Exact 1627a2950f1a345c3312477f89de54e2fc2c7e80 all three CI PASS. Initial repository inventory, proposed member allowance rule and legal research: docs/ARTALES_C3_INITIAL_INVENTORY_20261209.md. Seller/market/contract classification unverified; no final legal text or checkout changes yet. Online withdrawal functionality and durable acknowledgement are release gates where applicable (Czech Act 159/2026 effective 2027-01-01). No production change.

## Owner approval 2026-12-09 — superseding pending allowance decision
Owner approved retention of all previously granted member unlocks, used or unused, when ordinary payment failure is first discovered after actual completion; no retroactive charge, no new credits, exact unused affected AT correction, preserve independent co-funding and benefits; proved abuse separate proportional review. Existing before/during/cancel matrix approved. C2e.3d candidate amended; exact new HEAD CI pending. See docs/ARTALES_C3_CUSTOMER_POLICY_AND_LEGAL_REQUIREMENTS_20261209.md and docs/ARTALES_C3_TERMS_MODULES_DRAFT_20261209.md. No published legal text, no production changes.
