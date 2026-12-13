#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
call() {
  psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$1','manual_qr','$2',500,'EUR','$3')->>'code';"
}
actor=c1000000-0000-4000-8000-000000000001
o7=c2000000-0000-4000-8000-000000000007
o8=c2000000-0000-4000-8000-000000000008
call "$o7" proof-concurrent "$actor" >"$tmp/a" &
a=$!
call "$o7" proof-concurrent "$actor" >"$tmp/b" &
b=$!
wait "$a"; wait "$b"
[[ "$(cat "$tmp/a")" == fulfilled && "$(cat "$tmp/b")" == fulfilled ]]
[[ "$(call "$o8" proof-concurrent "$actor")" == payment_identity_conflict ]]
psql -X -v ON_ERROR_STOP=1 -c "do \$\$ begin if (select count(*) from public.reader_credit_ledger where metadata->>'order_id'='$o7')<>1 or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'='$o8') then raise exception 'Concurrent duplicate issuance'; end if; end \$\$;"
echo 'PASS: concurrent fulfillment/replay and cross-order payment identity'
