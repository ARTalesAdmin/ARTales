# A4 v1 — targeted application-level abuse guard

Status: isolated proposal, from main 87e728c7df3fe105a2452df2729723437ba37bf1. No DB migration, dependency, external provider, Env or production configuration change. Does not authorize merge/deploy, commercial release, withdrawal activation, or a firewall change. No Nexus dependency.

## Inventory and scope

Reviewed the 18 current API routes and authentication/withdrawal/checkout actions on main. Existing authorization/RLS, storage scope checks, canonical QR guards, consent and internal job secret remain authoritative. Current Next server-action body limit is 32 MB specifically for literary editor submissions: **do not lower it globally**. No generic rate limit on public pages, gallery, reader routes, catalogue images, sitemap/robots, or editor bulk content. Media catalogue remains session-independent and cacheable.

Implemented early admission in Next proxy before middleware auth on only selected paths; method and route family determine a **fixed** bucket, never the supplied ID/token/slug/email. JSON POST headers validated before provider work; hard bounded streaming body reads in actual route handlers (no Content-Length bypass, 10 s body-read timeout, no compression, UTF-8 object only). Normal analytics opt-out is an actual no-op before session refresh. Consented telemetry uses existing auth inside the validated route; input must match beacon contract; query/fragment and cross-site referrer path are never recorded. No consent/tracker expansion. Reader notes retain existing RLS/session restrictions plus per-account warm-instance mutation admission, valid UUID/slug, finite progress/timestamps, and private no-store responses; caller identity is not accepted. Auth login, registration, recovery, password reset and invitation registration use direct action admission before provider operations, bound credential fields, duplicates/files rejected, existing redirects and auth authority preserved. For selected auth form POSTs the 64 KiB declared length is only an early **hint**, not a proven per-action streaming cap (Next may parse before action, and a missing Content-Length cannot be prechecked); the 32 MB global framework cap remains.

## Initial fixed-window budgets per warm runtime

| Route/action | Source / 60 s | Total / 60 s |
| --- | ---: | ---: |
| Consent analytics | 120 | 1200 |
| Notes read / write (separate) | 180 | 1800 |
| Private reader/editor media | 600 | 6000 |
| QR image / issued document (separate) | 60 | 600 |
| Invite lookup | 60 | 600 |
| Auth HTTP entry POST | 60 | 600 |
| Login action | 30 | 300 |
| Registration / invite registration (separate) | 12 | 120 |
| Password recovery mail action | 8 | 120 |
| Reset password action | 20 | 240 |
| Notes write (verified account, separate) | 180 | 1800 |

A fixed window can permit bursts across a rollover. The Map size is bounded by the total admitted requests in each named window; synchronous admission precedes upstream awaits. A 429 API response has Retry-After seconds and no-store; auth action redirects to a generic retry notice (no account-target keyed lockout). Limits are initial conservative engineering defaults, not traffic-derived or guarantees. Shared NATs and legitimate large bursts may encounter limits; review before launch.

Source is a runtime-ephemeral salted digest of a single valid, normalized Vercel ingress IP; only trust the documented platform header when VERCEL=1, no generic forwarded headers. Missing/untrusted input uses the finite total bucket, not a misleading IP. Notes mutation additionally uses a digest of a verified account, not JSON input. No new persistent IP/identity collection, logs, analytics or consent; per-window keys clear lazily on the next access or process termination. No attacker-controlled keys beyond validated source digests, no per-path/token cardinality growth.

## Explicit non-goals and deployment follow-up

**This is warm-process defense in depth, NOT a global rate limiter, bot firewall, DDoS guarantee or authorization control.** Different instances, regions, cold starts and direct Supabase traffic are outside its counter; proxies can aggregate sources; local testing cannot prove the live edge trust boundary. Supabase native Auth limits, existing RLS and storage authorization remain independent. Direct PostgREST note traffic and large historical note list pagination/storage quotas are not solved. No broad anti-scraping policy (B6), no challenge/CAPTCHA, no artificial lockout of specific email accounts. No web withdrawal limiter is activated; its existing CLOSED gate stays, and before opening the legally important submission route needs a dedicated abuse/retry/acknowledgement design with a usable fallback (do not silently discard a declaration). No changes to QR purchases, economics, email delivery or editorial AI budget.

For a later separately authorized launch, inspect **existing** Vercel WAF and Supabase Auth rate limits read-only, verify the live ingress header and region behavior, then propose log-only narrow rules for costly entry routes and tune with actual traffic; changes, challenges, costs and enforcement require approval. WAF counters also have documented regional scope; if hard shared quotas become necessary, use a separately approved shared mechanism. Do not blanket challenge/limit robots, public catalogue or future signed provider webhooks. Official platform docs: https://vercel.com/docs/headers/request-headers and https://vercel.com/docs/vercel-firewall/vercel-waf/rate-limiting . More validation before opening paid operations: approved isolated or production release-window smoke, verify actual Auth, 429/Retry-After, normal login and recovery, busy reader and image-heavy books. No provider mail/production access in this PR. If integrating D5 #417 (also touches proxy.ts), combine the narrow A4 admission with its locale/SEO logic and rerun both CI suites against the integrated head.

## Tests and rollback

Unit tests for local admission including concurrent attempts, rollover, total cap, isolation and trusted header parsing, body-size/header/timeout guards, telemetry/notes/credential validation. Build and HTTP smoke use fake loopback Auth/PostgREST/Storage and synthetic identities/headers; verify no upstream admission for consent denied/invalid/rate-limited telemetry, actual consented beacon, protected notes, public cache/session isolation, real Server Action credential/recovery behavior. No true provider authentication, delivery, production WAF or multi-instance correctness is asserted. Run existing identity and semantic/media regressions on exact head. Rollback: revert this PR; no DB state, Env, WAF or new provider effect to undo. Other planned blocks remain independent.
