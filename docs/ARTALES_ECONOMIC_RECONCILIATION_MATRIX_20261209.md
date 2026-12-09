# ARTales economic reconciliation — cases and policy decisions
2026-12-09. Draft PR #394, no production authority. Exact previous HEAD 26d12916f8614855f6ffc8bedc24647ea8350a66 all three CI PASS (economic 48279056405, identity 48279056489, editorial 48279056407). C2e.3c.2 adds isolated edge-case/concurrency tests and a conservative expired mixed membership review fence. New exact HEAD CI pending.
 
## Matrix
"Supported" means candidate path exists; prior exact-head CI green where indicated, not a released feature. "Review" means no automatic debit/access loss; administrator task persists. Customer-visible text CS/EN, plain language. Cash movement separate from internal AT changes.
 
| Situation | Internal resolution | Customer information / admin task | Status |
|---|---|---|---|
| Payment issue, all AT unspent | Hold exact remainder; reviewed reversal or verified replacement/dismissal | Inbox: payment issue, available options; no cash-refund claim | Supported C2d/C2e |
| Some AT consumed, customer chooses other AT | Charge exact consumed amount from verified available other credits; remove affected remainder; preserve rights | Consent to exact amount, receipt | Supported C2e.1 |
| Insufficient other AT or changed funds | No partial debit, no negative wallet; replacement or revised proposal | Explain amount unavailable; admin task | Supported |
| Replacement before any internal reversal | Verify actual full payment with captured amount/currency and unique identity; no second AT issue; release hold | Payment instructions then confirmation | Supported |
| Replacement after partial reversal | Exact outstanding minor-unit amount; no new issuance | Confirm specific difference; review rounding or excess | Supported exact amounts only |
| Customer selects cancellation of exact direct books | Deactivate affected grants, remove original remainder, preserve independent access and history | Confirmation and option to unlock again | Supported |
| Membership active, payment issue | Reviewed exact pause for wholly affected period, hold linked unused unlocks; keep books during resolution | Remaining time saved only during actual suspension | Supported |
| Paid while membership paused | Financial closure separate from restore; schedule exact remaining time behind other paid periods | Separate payment and restore messages | Supported |
| Future period paused | Save full not-yet-started duration; unrelated periods unchanged | Restore exact time on settlement | Supported |
| Customer chooses cancellation, wholly affected membership | End effective access, debit linked unused unlocks, cancel attributable book grants; preserve history | Cancellation receipt; independent purchases unchanged | Supported |
| Mixed current/future membership; one failed source | Cancel indivisible period and linked benefits; return exact independent co-funding to original source | Quote return before choice; actual receipt | Supported if all sources provable and uncorrected; C2e.3c.1 green |
| Mixed multiple independent sources, original remainder already reversed / zero | Return exact source shares; no duplicate or zero reversal | Exact returned AT; prior history retained | C2e.3c.2 tests pending |
| Already elapsed mixed period | No ordinary automated/full co-funding return; explicit review, preserve existing evidence | No quoted return; admin determines fair terms | C2e.3c.2 conservative fence, owner decision pending |
| Fully elapsed solely affected period | No time to restore; exact persistent benefits cancellation possible only with reviewed consent; no retroactive time | Explain actual scope, no invented time | Supported path; dedicated elapsed regression still open |
| Mixed allowance/overlapping periods during dispute | No guessed proportional pause or blanket hold; review | Offer payment resolution, preserve independent access | Review |
| Two disputed sources / recursively substituted payment | No double correction or guessing; stale consent invalidated; trace dependencies | Manual case linkage and updated proposal | Review; no automation |
| Source unknown, legacy opening, changed grant or contribution | Do not invent allocation, revoke unrelated rights or claim support refund | Manual review | Review |
| Customer does not reply in 14 days | Create/review overdue task; no automatic sanction | Contact record, Inbox, dates; check notice and eligibility | C3 policy gate |
| Contact unavailable/failed, email reply only | No inference of delivery or consent; task remains visible | Manual log; authenticated choice preferred | Review / C3 |
| Fraud, admin error, withdrawal, statutory rights | Distinct eligibility and evidence; exact safe internal correction where supported, no assumed external refund | Specific customer explanation; escalate | C3 separate policies |
| Cash transfer duplicate, overpayment, unrepresentable fraction | No silent consumption/reissue/rounding; review actual cash and identity | Explain amount, confirm instructions | C3/C5 policy gate |
| Goodwill compensation | Separate explicit audited decision, never disguised as original source correction | Explain actual concession | Later explicit policy |
 
## Owner decisions (do not block technical validation)
1. Already elapsed mixed membership: recommended individual review, no blanket promise to return entire independent share after full access elapsed. Decide whether refundable co-funding should follow whole-month, remaining-time, or discretionary rule; consumed persistent unlocks and legal rights must be considered separately. No code change implementing a financial formula until approved.
2. Nonresponse: proposed 14 calendar days from documented eligible notice, not draft creation. Recommended at first manual review and optional second notice; missing/failed contact stays review, no automatic revoke. C3 to validate applicable terms, notice method and statutory rights before enabling sanctions.
3. Repeated/overpaid/rounded or multiple-disputed funds: default individual review, no account debt and no automated chain. C3/C5 establish exact money policy. Fraud/withdrawal separate; do not treat as ordinary failure.
4. Goodwill: explicitly separate compensatory extension or credit from economic correction. No automatic bonus.
 
## C2e.3c.2 validation and release boundary
Candidate: expired mixed period makes co-funding return plan unavailable (and if earlier quoted, invalidates the immutable offer when current evidence changes); no full co-funding formula. Existing pure paths unchanged. Customer wording remains conditional. Tests cover three sources (promo/bonus/paid), prior partial reversal and zero remainder, expired mixed and unknown source no mutation, linked books, historical immutable grants, concurrent duplicate/conflicting cancellation and spend vs cancellation with fresh consent. Previous suites rerun. Actual legal terms, final production-shaped access/RLS/storage and ledger source inventory, authenticated smoke, migration PLAN/APPLY, fresh main and release authorizations remain. Further dedicated pure elapsed/grant change/adversarial tests may still be useful; no claim of exhaustive formal proof. Risk high; DB yes (candidate only); Env no. Revert branch-only before release; forward correction if live. No merge, canonical migration, production mutation, external emails/refunds or Nexus. Supabase changelog markdown inaccessible, documentation lookup returned Tables and Views; no new platform API introduced.
