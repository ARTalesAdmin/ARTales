# ARTales Analytics / KPI model

Version: v0.9.6b

## Principle

`page_views` remains the raw event log. It is useful as a rough activity pulse, but it is not the same as readers, visits, reading time or author performance.

The dashboard now derives more meaningful layers from the raw events:

- raw page views
- unique sessions
- active signed-in users
- public/account/member/admin environment split
- work detail views
- reader opens
- purchase intents
- online unlocks / future downloads

## Page view classification

Each new page view stores:

- `environment`
- `event_type`
- `entity_type`
- `entity_slug`

Examples:

| Path | Environment | Event type | Entity |
| --- | --- | --- | --- |
| `/work/example` | `public` | `work_detail_view` | `work:example` |
| `/reader/example` | `reader` | `reader_open` | `work:example` |
| `/account/library` | `account` | `account_page_view` | account |
| `/member/admin/dashboard` | `admin` | `admin_page_view` | admin |

## Future author transparency

The same event model can later power author dashboards:

- work detail views
- reader opens
- unique sessions per work
- online unlocks
- PDF/EPUB downloads
- purchase interest
- paid purchases
- revenue share / provision calculation

Do not use raw page views alone for author payout. They are too noisy. Payout logic should combine purchase/payment data, entitlement/download events, and agreed author rules.

## Future work

Possible next steps:

- reading heartbeat / active time estimate
- author dashboard
- work-level CSV export
- reader retention cohorts
- download events
- author revenue-share statements
- editor/member contribution analytics

## C3a.4b candidate — consented analytics (2026-12-10)
This supersedes the earlier raw-event collection description for new events only after release. Optional measurement starts only after affirmative browser preference; refusal/absence no event. Public and reader allowlist; validated published work or visible author/collection only. New rows contain classification, canonical path and optional 24h random session, no account ID, referrer, raw user-agent, query/fragment or private paths. Metadata marks consented_v1 and notice version. Sessions are approximate, not unique people; no identity cohort, no reading time. Prior records retain old semantics, are not evidence of consent, and must not be directly compared with new coverage. Historical account/member/admin/checkout/auth view and active signed-in counts no longer accrue in this stream. Passive purchase intent on checkout redirect is disabled (GET/prefetch is not an explicit customer action); historical intent rows remain, future consented explicit public CTA event may be designed separately. Real orders, payments, registrations, AT/entitlements and security events remain independently derived from their authoritative records. No change to payment, price, ledger or accounting logic. No data deletion or retention automation in this candidate; separately assess old records, retention and provider logs. No new migration; verify live HTTPS browser and actual insert only in authorized environment before release.
