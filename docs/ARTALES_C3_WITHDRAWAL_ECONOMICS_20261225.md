# C3c — withdrawal economic settlement

Prerequisite: C3b withdrawal intake (#411; migration 20261225191652). This PR is separate from the intake and does not open the public withdrawal form or purchase gate.

## Exact behavior

- Existing C2 consumption policy is oldest provable emission first (FIFO, stable timestamp/ID order). Older unclassified credit remains a separate legacy pool; no reconstructed allocation. Active holds are skipped.
- On a verified intake/order link, reserve only remaining AT of an exactly documented, fulfilled and paid top-up. A failed economic check does not discard the notice. Unidentified, unproven, corrected, unpaid or non-top-up orders are manual review only. No historical automatic reconstruction.
- Admin dossier: issued, consumed when registered, held, available; related grants with exact debit proof; append-only decisions. One terminal credit decision (release or exact reversal). Exact membership periods are displayed. Individual revocation only when the grant is not deactivated and entirely funded by the linked emission; mixed/unknown funding is review-only. Membership revocation includes its provably unused member allowance; derived books are individually reviewed, not removed automatically. No deletion of already downloaded files.
- Refund/payment state is independent. No automatic transfer, refund or repayment request. Bank refund, external communication and any partial monetary settlement remain operator decisions. Do not equate revocation with legal entitlement to a refund or denial.
- A case with active hold cannot close. The old payment correction path refuses a new customer-withdrawal correction and any new correction while a linked withdrawal is open or a hold is registered. Existing correction replays remain unchanged; use the refund case instead. Duplicate requests return the same decision; stale revisions fail closed. No blanket account block. Pending payments are not paused automatically; review order state before confirming payment and manually register after evidence exists where appropriate. Account deletion is not changed here: before any manual profile erasure resolve and preserve legally justified evidence for open cases; the existing profile cascade can remove the operational case and ledger, leaving only historical IDs. Define the retention/erasure procedure before opening sales.
- Public withdrawal activation is a separate release decision; acknowledgement by durable medium and abuse controls must be ready. Only the intake UI gate remains closed; admin-side manual processing may be available after C3b migration.

## Rollout and recovery

1. Merge, deploy and apply C3b first; verify exact migration ledger.
2. Review C3c against current main and actual production catalog, including ACLs and existing economic RPCs. The migration itself rejects drift in the nine canonical function bodies to be replaced. Merge/deploy only with explicit approval. Run exact production PLAN; APPLY separately authorized. No writes in PLAN.
3. Before opening gates, exercise synthetic receipt/hold/release, expiry/rights and manual operations in an isolated environment. Verify actual production wallet contract after APPLY with read-only checks.
4. App may be rolled back to the prior version before any C3c holds are created. After reservations or decisions exist, do not roll back wallet enforcement or delete evidence; freeze new affected writes if needed and prefer forward remediation. No destructive rollback migration.

## Evidence

Local native PostgreSQL 17 applied the exact predecessor migrations and C3c, rejected a deliberately injected late DDL collision atomically, and passed the synthetic verification SQL including FIFO, exact holds, unrelated spending, duplicate/stale actions, mixed funding, release, rights, repurchase and membership allowance. Provider integration additionally tests the pinned CLI ledger, non-superuser rollback, actual PostgREST denial and concurrent spending/receipt; that check must pass before merge.
