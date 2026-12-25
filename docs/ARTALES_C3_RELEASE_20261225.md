# C3 — commercial completion, 25 December 2026

Working release checklist. The checkout purchase flag remains closed. This is not a policy release, a claim of compliance, or permission to create historical evidence.

## Source and current state

- Main after PR #406: 2925004f748c6f996ca26370d95db04b1b72e3fa. PR #404 / #405 supply admin customer records and manual support; QR fulfillment and wallet provenance C1/C2 are deployed. C4a Inbox is deployed. No direct automatic mail send, automated bank check or customer decision submission is implied.
- The draft C3 baseline, full paired legal texts, merchant profile, version registry and contract/receipt candidates remain in PR #394 at 0b2d628e632d560b4f993b3e20e88949926379d3, especially `docs/ARTALES_C3_HANDOFF_20261210.md`, `docs/ARTALES_C3_TERMS_V1_DRAFT_20261209.md`, `docs/ARTALES_C3_CONSUMER_RIGHTS_V1_DRAFT_20261209.md` and `docs/ARTALES_C3_PRIVACY_V1_DRAFT_20261209.md`. These are review sources. Do not merge the whole PR.
- Current terms/privacy are general operational notices. Current checkout does not persist released commercial documents and affirmative contractual acceptance. July 22 legacy test order: no retroactive proof or receipt.
- First production-compatible increment adds bilingual purchase help, direct order-specific manual email drafts and a voluntary email withdrawal template. Case remains manual. This is useful now, without schema or payment changes. The template is not the online withdrawal submission function.

## Decisions for final texts / seller

Confirm the actual seller and data controller, registered address and registration, business contact and monitored complaints channel. A proposed merchant profile exists on #394; identity and current factual particulars require owner confirmation before publication. Keep the public email info@artales.net. Verify offered markets, price and tax presentation, whether support is a voluntary contribution or consideration, contract formation moment, and product-specific treatment of AT top-up, AT spend, membership and book unlock. Do not infer identity from receiving bank account or presume VAT status. Confirm retention and data controller/processors; case/evidence history must survive for its justified retention period, review current profile-deletion cascade. No broadly worded waiver, retroactive acceptance or fabricated delivery.

## Required increments before opening paid purchases

| Increment | Acceptance |
| --- | --- |
| C3a.1 public information (this PR) | CS/EN help reachable from legal index, order card and QR page. Contact draft carries only owned order ID; actual sending remains with customer. |
| C3a.2 policy and checkout | Final verified CS/EN terms, privacy, rights/form, merchant identity; exact offer/currency/price and explicit binding action on reviewed checkout. Capture immutable policy/offer and any specific affirmative request/consent. No historical inference or automatic renewal. |
| C3a.3 confirmations and receipt | Durable confirmation to customer at applicable time, stored exact version; receipt based on verified payment/fulfillment, date of issue separated from actual payment occurrence if unknown. Own copies, downloadable PDF or text, no duplicate monetary event. Existing candidate contract/receipt RPCs must be reconciled with production C1/C2, not blindly added. |
| C3b withdrawal and complaints | Submit actual declaration in UI when applicable, confirm content/date/time on appropriate durable medium, route a single case to admin. No approval gate on declaration, no automatic refund or unrelated AT debit. Distinguish cancellation of unpaid QR, statutory withdrawal, defects, fraud and payment correction. Confirm complaint and resolution with evidence. |
| C4c/D1 transport | Receipt and contractual confirmation delivered through the required channel, actual delivery status and idempotent retry, manual fallback. Test Resend in isolation. Do not count Inbox read as consent or email delivery. |
| C6 and release | Cash flow/reporting by currency, refund/correction evidence, retention/backups, end-to-end isolated verification and explicit purchase activation. |

## Current legal source checks (25 December 2026)

- EU Consumer Rights Directive (consolidated), Articles 6, 8, 9 and 16: [EUR-Lex](https://eur-lex.europa.eu/legal-content/EN/ALL/?uri=CELEX%3A02011L0083-20260927). Review required pre-contract information, binding order and durable contract confirmation; distinguish services and immediate digital content. A link to changing terms is insufficient as the sole confirmation. 
- Czech Consumer Inspectorate [online purchases](https://coi.gov.cz/faq/a-nakup-pres-internet-2/) and [withdrawal for digital content/services](https://coi.gov.cz/faq/f-odstoupeni-od-smlouvy-o-poskytovani-digitalniho-obsahu-ci-sluzby/). Assess statutory rights separately from internal 14-day economic review. 
- Czech Act [159/2026 Sb.](https://e-sbirka.gov.cz/sb/2026/159), [ČOI explanation](https://coi.gov.cz/tlacitko-usnadni-odstoupeni-od-smlouvy/). Effective 1 January 2027, new § 1830a online withdrawal function for qualifying online distance contracts while withdrawal right applies; design conspicuous accessible submission and acknowledgement of receipt containing declaration and date/time on durable medium. Email template is an additional manual path only. Verify implementing details before live release. 
- The actual products and merchant facts determine applicability. These sources identify implementation requirements; do not present this checklist as final legal approval.

## Release boundary

This increment changes UI and help only. DB no, Env no, no new purchases, no external messages, no migration, no actual legal contract revisions. Review both languages and contact draft without transmitting a message. Revert this PR if necessary. Later database changes need separately approved canonical migration, PLAN/APPLY, test proof and live verification.

## C3a public Info revision (25 December 2026)

- Owner confirmed the first seller/controller is the OSVČ in the merchant profile from #394, confirmed its details current, and explicitly approved public website and repository publication. Extract that immutable version only; all current public identity details read from the active profile. A future seller transition must add a version, not mutate the existing one. Contract capture and historical receipts are still separate work.
- Six public Info pages retain their URLs, display consistent CS/EN navigation, metadata, practical language, merchant/contact details, and statutory rights/ADR information. Current purchase gate remains closed. The withdrawal email remains an optional manual route, not the statutory electronic submission function.
- GDPR Articles 12–14: [EUR-Lex](https://eur-lex.europa.eu/eli/reg/2016/679/oj/eng). Current account and reading functions, payment records, recipients, purposes/bases, and data rights disclosed; link notice before registration and from account settings. Actual transfer mechanism and provider regions/DPAs, retention schedule and enforcement (analytics, logs, backups, account lifecycle), public attribution/sync and other storage inventory must still be verified, with updated disclosures. Do not claim completion of GDPR compliance. Verify actual registration particulars/registry if additionally required.
- [ÚOOÚ cookie guidance](https://uoou.gov.cz/verejnost/qa-otazky-a-odpovedi/cookies): prior analytics used persistent localStorage without consent. New optional preference is off unless the browser explicitly allows it; 180-day versioned preference, consent checked on browser **and** API before insertion; no query/fragment or full referrer in new rows, tab session not persistent identifier. Refusal/revocation needs no account and does not affect reading. The prior identifier is no longer accessed. Earlier events remain untouched. Existing dashboards will show consented activity only, with session counts not comparable directly to the prior persistent-identifier model. Consent evidence and legacy-data retention/cleanup need separate verified implementation; no deletion in this PR.
- [ČOI complaints](https://coi.gov.cz/pro-podnikatele/informace-pro-prodejce-zbozi-a-sluzeb/reklamace-zbozi-a-sluzeb/), [digital content withdrawal](https://coi.gov.cz/faq/f-odstoupeni-od-smlouvy-o-poskytovani-digitalniho-obsahu-ci-sluzby/), [ADR](https://coi.gov.cz/mimosoudni-reseni-spotrebitelskych-sporu-adr/): reasonable complaint resolution period for digital content/services, statutory remedies, 14-day withdrawal as a general rule without implying automatic waiver; practical operator duties still need enforceable workflow and actual confirmations.
- No DB, Env, sale activation, data deletion, or messages sent. This is a public information and optional analytics revision, not the C3 paid checkout release.


Verified deployment regions: production Vercel `iad1` (US), Supabase ARTales `eu-central-1` (EU). Public vendor terms: [Vercel DPA](https://vercel.com/legal/dpa), [Supabase DPA](https://supabase.com/legal/customer-resources/data-processing-addendum), [Resend DPA](https://resend.com/legal/dpa), [Zoho GDPR](https://www.zoho.com/gdpr.html). Verify the actual account agreements, including executed Zoho DPA, provider data residency, onward transfers and applicable safeguards; public vendor terms alone do not prove the actual agreement.
