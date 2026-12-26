# Customer experience consolidation — 26 December 2026

Based on production main d2b2eca40feae6aa1ac6222e4db4ad66dfd6fa8c (PR #412); presentation-only, no commerce activation. Keep terms, released evidence, seller identity, prices, all requests/actions, database and environment unchanged.

## Findings and scope

- Public credits advertised top-ups during the closed purchase gate, presented PDF/EPUB as available, and used abstract/duplicated marketing writing. New reader-oriented price/benefit layout uses existing theme tokens and canonical pricebook; explicitly distinguishes available reading, paused payments, and planned formats.
- Account credit and membership showed buy CTAs while purchases are paused. Reflect the existing flag in presentation; existing-credit activation and gifts remain unchanged. Available credit is distinguished from total/held credit. Existing orders and issued copies remain reachable.
- Checkout closed states use one bilingual availability notice; future open-state package descriptions are localized separately from the canonical offer, with no price/code/contract changes. QR errors no longer expose internal environment-variable instructions. Review keeps original contract language and explicit binding controls.
- Messages use a clear Czech name and explain that replies are manual by email; preference and help are linked. The account nav marks the current page; settings wording distinguishes contact choice from marketing consent.
- Info purchase help points to issued documents in the account and keeps manual fallback. Withdrawal form aligns fields with theme tokens; gate, declaration, rights text and acknowledgement unchanged.
- Staff navigation, customer directory, cases, account details, withdrawal/reservation and notice panels, and QR payment operations now use Czech/English presentation copy (staff profile preference, then locale cookie). Dates are displayed in Prague time, monetary and AT actions retain their original semantics. Payment cards use the customer-care theme; manual bank settlement remains clearly separate from internal credit decisions.
- Case correspondence retains the correlation subject, manual email recording, and actual Inbox submission. Optional editable reply copy is offered in the customer's language (both if unknown); it never sends or records anything. Customer-authored text, past correspondence, and historical/issued contractual evidence are not translated or rewritten. Existing purchase contact and notice mail drafts already have both languages and remain unchanged.
- Welcome unlock confirmation and Inbox wording are consistent with the account experience; no entitlement or message action changes. Older editorial workflow pages beyond these economic/customer care sections are not comprehensively translated by this PR.
- Release of commercial terms, durable delivery, bank automation and true end-to-end account testing remain separate. Existing terms and privacy/legal substance are not recertified by UX changes. No change to public gates.

## Verification and release

Risk medium, target production safe only after preview review, DB no, Env no. Revert this isolated PR to roll back app presentation; no DB rollback is required. Review both public languages/themes and narrow viewport; confirm account navigation, wallet and membership, order records, downloadable document links, communication preferences and inbox using authorized test accounts. Closed checkout/withdrawal gates must remain closed. No live payment, withdrawal or communication side effects are required for testing.


## Final review — presentation follow-up

- Avoid conflicting guidance for old unpaid orders while the purchase gate is closed; historic order detail remains reachable. Cancellation/correction wording does not certify a bank refund.
- Localize known staff status and entitlement display codes without changing their stored values or unknown-state fallback. Remove a duplicate empty message.
- Improve narrow-width payment recap wrapping, theme-aware status colors, and separate manual-operation panels. Do not change any form action, required evidence, role or economic transition.
- Previous exact preview 95be5e9: Vercel READY, both isolated economic PostgreSQL 17 and editorial integration workflows passed. Browser authentication blocked access to the protected preview; production reference inspected only. Full authenticated browser review still requires an authorized test session; do not treat source/HTTP smoke as visual proof.
