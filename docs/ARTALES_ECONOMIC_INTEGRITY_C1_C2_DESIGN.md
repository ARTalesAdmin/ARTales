# ARTales C1/C2 — economic integrity design

Date: 2026-12-06. Status: design proposal, not implementation or release authorization.
Base: 8cfc303bc07f0cdbb28dceb9d49b429adf158799 (main).
Scope: C1/C2 of ARTALES_COMMERCIAL_READINESS_RECOMMENDED_V1.md only.
Risk of proposed implementation: high. Design-only commit: DB no, Env no.
No Nexus dependency; no production writes, price changes, new payment gateway or customer-data repair.

## Invariants

- Retain orders, order_items, purchase_intents, reader_credit_ledger, reader_member_unlock_ledger, reader_entitlements, membership_plans and existing reader/account UI. Do not introduce a parallel wallet or order ledger.
- An order captures its trusted server-calculated purchase terms, currency, integer minor-unit amount and credit quantity. Preserve historical terms, current pricebook, CZK conversion configuration and offers. Do not reprice existing orders or derive credits from paid currency amounts.
- A verified payment is a provider-scoped immutable payment identity, associated order, exact amount/currency and evidence of verification by a trusted server adapter. A customer payment report is not verification. The QR reference identifies an order, not a bank transaction. A stable real bank transaction identifier (not generated from an order ID) should be recorded by the QR operator when verifying a new payment; future gateway adapters normalize verified events to the same contract. No card/bank credentials or raw statements in order metadata, logs or source.
- One confirmed payment identity can settle at most one order; one order can be fulfilled at most once. Same input replays return the original success/outcome without another economic effect. Conflicting identity or terms fail closed. No automatic application of uncertain, late, mismatched, partial or additional payments.
- Support orders settle without AT issuance; top-up orders issue exactly the purchased AT once. Membership activation, gifts and online unlocks continue to use existing RPCs and the same ledgers and entitlement model.
- Serialize mutations involving the same order and the affected wallet using a consistent lock order compatible with the existing account row locks. Do not read balances before locking the account. State transitions, item fulfillment, ledger entries, evidence and result commit together or not at all. Retain the existing READ COMMITTED requirement. Any exception after a write must roll back, not return a partial success.
- Economic ledger entries are append-only for the flow; corrections are compensating entries linked to their original issuance. Stable identifiers, database uniqueness and state checks enforce the business meaning, not only a UI button or a form token.
- Server actor identity comes from the authenticated profile, not a submitted user ID; admin confirmation requires active admin authority and trusted server-only RPC execution. Preserve active-account and existing RLS read boundaries. New RPCs use SECURITY INVOKER, restricted search_path, explicit EXECUTE ACL and effective privilege tests. Never expose service credentials.
- No silent mutation of inconsistent historical state, no automatic re-crediting, no fabricated historical payment IDs. Reconciliation is a read-only diagnostic until separately reviewed.

## Implementation increments

### C1a — order lifecycle and verified-payment fulfillment

1. Reuse existing order identity and provider_payment_id; review unique provider/payment identity and order-level business keys, including legacy rows, before adding constraints. Use durable request identity for checkout creation, with same-key/same-terms replay and same-key/different-terms conflict. Preserve the existing package and country selection and server price resolution. Create purchase intent, order, item and payment reference in one transaction. Explicitly handle payment reference collision; do not generate duplicate reference silently.
2. One canonical provider-neutral fulfillment RPC called by trusted server adapters. Validate account, order and item identity, allowed product kind, quantity, consistent captured terms, amount and currency, payment evidence and current state. Lock account and order consistently, validate again inside transaction. Record confirmation and issue credit if applicable, set item/order terminal state and persist stable outcome together. Return machine-readable result codes. QR admin adapter can confirm and fulfill in one action; any retained staged confirmation or retry must use the same validated lifecycle, not another issuance path. Historical paid-but-unfulfilled orders need validated reconciliation, not assumed proof.
3. Put user payment-report and pending cancellation, admin cancellation and technical reversal on the same state/locking boundary. Customer cancellation never cancels a settled payment. Terminal states do not reopen from a repeated action. Use verified event identity plus a unique order/operation key for reversal, derive compensating amount from original issuance rather than current mutable metadata. A credit correction does not itself send money; do not claim a bank refund unless separately verified.
4. Decide treatment of insufficient remaining AT for a paid-order reversal with product owner before activating it. Existing privileged adjustment semantics and historical tests distinguish this from customer overspending. Recommended conservative default for the new QR flow: return a reconciliation-required outcome with no partial state change, rather than automatically taking away already-granted rights or creating undocumented debt. Keep refund policy, chargebacks and actual transfer of money in C3/C5. No blanket change to unrelated admin adjustment semantics.

### C2 — wallet and entitlement coherence

- Reuse A1.1/A1.2 functions, request parsing, existing per-account lock, debit guard, welcome marker, entitlement uniqueness and regression tests; preserve membership prices, allowance, bonus, extension and permanent access semantics.
- Inventory all active write call sites before cutover. Move internal manual entitlement grant and request approval/rejection onto a serialized transaction consistent with the entitlement/account lock; preserve existing legitimate administrator/editor workflow and provenance of existing grants. Do not spend AT or replace a legitimate active grant on retry. Atomic request review and grant; concurrent review has one outcome.
- Validate consistency of the wallet, membership allowance ledger and entitlement outcomes. Keep balances derived from existing authoritative ledger, with correct credit-type filter, complete aggregation and explicit read errors; do not add a separately mutable balance. Preserve existing reader access/UI and avoid reader rendering changes.
- Review the legacy membership RPC overload after current deployed/rollback callers are proven migrated; do not revoke compatibility blindly. Existing A1 behavior remains regression-tested.

## Tests and acceptance

Extend .github/workflows/artales-economic-rpc-authority.yml and the disposable PostgreSQL 17 fixture with production-shaped order/intent/item constraints, ACL/RLS and synthetic data; add scoped application tests and ensure changed QR/admin paths trigger CI. Execute exact candidate migration, not an approximation; keep existing A1 tests unchanged except additive fixture coverage. Include:
- top-up and support; all current package/currency cases; preserved terms after configuration change;
- actor/ownership and inactive account checks; anon/authenticated write and RPC denials; permitted own reads;
- checkout creation replay, changed terms conflict, concurrent checkout and reference collision;
- pending/paid/fulfilled/cancelled/refunded compatibility, invalid transitions, payment report alone, provider identity replay/conflict across orders, currency/amount mismatch, missing or ambiguous item, unsupported kind;
- concurrent fulfillment/replay and confirmation vs customer/admin cancellation; reversal replay and simultaneous spend/membership; deliberate insufficient balance policy test;
- injected error between every economic write category, full rollback, retry after rollback/unknown response;
- entitlement grant vs paid/welcome unlock, competing approval/rejection, no duplicate debit or overwritten provenance;
- original membership, gift, unlock, welcome and account-access regression; application result/error/redirect mapping; build/typecheck/lint.
Do not claim production proof from synthetic fixtures or a preview. No live test payments.

## Release and rollback

Use the canonical production migration runner, exact main and fresh read-only ledger/checkpoint, one pending migration with exact digest, fresh PLAN and separate APPLY. Recheck Supabase auto-deploy coupling before any SQL merge. All runtime code/migration writes in isolated branch from verified main. Source merge, DB APPLY and application release require distinct approvals. Determine compatibility of still-deployed code before cutover; do not allow old and new issuance writers to process the same payment concurrently. If necessary use an explicitly authorized bounded pause of payment administration during DB/runtime cutover; do not invent production Env flags. Verify rollback compatibility before activating. Preserve committed ledger facts and evidence; never rollback by deleting financial rows or reverting to an unsafe writer. Unknown APPLY/fulfillment outcome requires independent readback before retry. Use forward corrective migration if needed, not historical replay, ledger repair or destructive restore. Post-cutover verify schema/ACL/ledger and read-only reconciliation; authenticated smoke checks only in approved safe scope.

No code, migration, production data, deployment or CI behavior has been changed by this design. Detailed live inventory and operational evidence are retained in the private work conversation, not published in the public repository. Implementation and specific reversal-policy activation remain pending.
