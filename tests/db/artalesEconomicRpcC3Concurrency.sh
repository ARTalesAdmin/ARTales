#!/usr/bin/env bash
# Disposable loopback PostgreSQL only. Never run on an ARTales project.
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ps(){ psql -X -qAt -v ON_ERROR_STOP=1 "$@"; }
# Fixture-only review already prepared under the successor bilingual release.
sql="set role service_role; select public.artales_confirm_qr_contract_review(user_id,id,review_digest,offer,true,true) from artales_legal_private.qr_reviews where request_key='c3-concurrent'"
ps -c "$sql" > "$work/a" & a=$!
ps -c "$sql" > "$work/b" & b=$!
wait "$a"; wait "$b"
cmp "$work/a" "$work/b"
[[ $(ps -c "select count(*)=1 from artales_legal_private.qr_confirmations c join artales_legal_private.qr_reviews r on c.review_id=r.id where r.request_key='c3-concurrent'") == t ]]
[[ $(ps -c "select count(*)=1 from public.orders where metadata->>'idempotency_key'='c3-concurrent'") == t ]]
[[ $(ps -c "select count(*)=1 from public.purchase_intents where metadata->>'idempotency_key'='c3-concurrent'") == t ]]
[[ $(ps -c "select count(*)=1 from public.order_items i join public.orders o on o.id=i.order_id where o.metadata->>'idempotency_key'='c3-concurrent'") == t ]]
[[ $(ps -c "select count(*)=0 from public.reader_credit_ledger l join public.orders o on l.metadata->>'order_id'=o.id::text where o.metadata->>'idempotency_key'='c3-concurrent'") == t ]]
grep -q 'order_confirmed' "$work/a"
echo 'PASS: concurrent confirmations return the same evidence/order and no duplicated economic event'
