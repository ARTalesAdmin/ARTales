#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
confirm() {
 psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_confirm_qr_contract_review(user_id,id,review_digest,offer,true,true) from artales_legal_private.qr_reviews where request_key='legal-concurrent';"
}
confirm >"$tmp/a" &
a=$!
confirm >"$tmp/b" &
b=$!
wait "$a"; wait "$b"
cmp "$tmp/a" "$tmp/b"
grep -F '"code": "order_confirmed"' "$tmp/a" >/dev/null
psql -X -v ON_ERROR_STOP=1 -c "do \$\$ begin
 if (select count(*) from public.orders where metadata->>'idempotency_key'='legal-concurrent')<>1
 or (select count(*) from public.purchase_intents where metadata->>'idempotency_key'='legal-concurrent')<>1
 or (select count(*) from artales_legal_private.qr_confirmations c join artales_legal_private.qr_reviews q on q.id=c.review_id where q.request_key='legal-concurrent')<>1
 then raise exception 'Duplicate confirmed order or evidence'; end if;
end \$\$;"
echo 'PASS: concurrent confirmation creates exactly one order/evidence'
