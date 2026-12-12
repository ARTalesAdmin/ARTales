# ARTales financial reporting foundation (C6 accelerated into C1/C2)

Status: owner-authorized scope, isolated candidate; not tax advice, production authorization or a complete accounting system.

## Decisions

- C6 remains the canonical financial reporting/accounting export workstream. Its data foundations and first administrator-only read model are pulled into C1/C2; C4 remains the customer journey.
- Do not integrate a bank API in the QR bootstrap. Manual QR stays until provider cutover; future verified machine authority must be scoped separately (no simulated admin actor). A gateway can own external refunds; bank reconciliation and payout/fee statements are separate from customer payment evidence.
- Customer withdrawal is a distinct event and eligibility decision, not a deletion of emission history. C3 must resolve applicable legal deadlines, classification and irreversible value. An administrator may resolve exceptions but must not gate a valid statutory withdrawal on approval.
- No EET integration now; retain channel/contact and seller/transaction context as future fiscal classification inputs. Recheck applicable obligations before launch or in-person sales. No assumed VAT, OSS, tax point, recognition or AT voucher classification.
- Historical bootstrap orders lack complete financial evidence; preserve their records. Do not treat legacy status as independently verified receipt, fabricate payment/settlement IDs or assume test/live from deployment alone. Capture explicit trusted test/live environment and seller identity before commercial reporting; leave unknowns visibly unclassified.

## Data contract and first aggregate

The existing order and AT ledger remain the authoritative internal records. The candidate fulfillment transaction adds a verified-payment snapshot (order, amount in integer minor units, currency, provider, verification method). It deliberately records bank receipt time, seller context and test/live classification as unknown until evidence is available. The typed fulfillment timestamp is the recorded confirmation time, not necessarily the actual bank receipt date. A later refund must not erase the original payment fact. Provider payment identifiers remain in the existing order field; use opaque adapter IDs, not account details.

The read-only service-role RPC artales_economic_report takes the server-authenticated admin profile ID and calendar year/optional month. It produces one consistent statement snapshot, half-open Europe/Prague period, capped at observation time. No raw customer IDs, bank details, writes or row-limited REST summation. Groups retain currency, checkout kind, billing country and provider. Billing country is not automatically tax residence. Canonical recorded confirmations and legacy paid assertions are separate; historical refund markers are not evidence of transferred money. Missing actual refunds, fees, payouts, net cash and tax are explicitly null, not zero. AT ledger opening/positive/negative/closing and source breakdown include historical entries; positive entries are not all new commercial issuance (they may be corrections). A balance is not a fiat liability estimate. Diagnostic counts include all-time status markers, not refund-period metrics.

Next increments: trusted seller/test/live snapshot, verified payment occurrence date, immutable refund events, provider fee/payout/chargeback reconciliation, invoice/receipt references, tax classification/rates/FX evidence, C2 attribution and derived management KPIs. Separate external cash flow, internal AT consumption and legally recognized revenue; no double counting or multi-currency summation. Accounting export is not a tax return. Actual expense capture and external accounting integration belong to later C6. No new customer fields are required by this read model.

## Release boundaries

Isolated SQL candidates remain outside supabase/migrations until exact migration preparation and approval. Admin reporting page and aggregate CSV are draft-only and must fail closed when RPC is absent. Separate authorized merge, database PLAN/APPLY, deploy and authenticated admin/reader smoke tests. Never use production preview data for testing. Existing misleading mixed-currency dashboard amount should be removed rather than silently converted. Verify aggregate permissions, historical evidence, period boundaries, currency isolation, no PII, rollback compatibility and export correctness before cutover.
