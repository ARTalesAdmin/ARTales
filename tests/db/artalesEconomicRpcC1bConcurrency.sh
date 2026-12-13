#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
u=c1200000-0000-4000-8000-000000000001
psql -X -v ON_ERROR_STOP=1 -Atq -c "insert into public.profiles(id,role,is_active) values('$u','reader',true);"
o="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_create_manual_qr_order('$u','correction-concurrent','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
[[ "$o" =~ ^[0-9a-f-]{36}$ ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$o','manual_qr','correction-proof-concurrent',500,'EUR','$a')->>'code';")" == fulfilled ]]
correct() {
  psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_open_economic_correction('$o','$a','fraud')->>'code';"
}
correct >"$tmp/c1" &
x=$!
correct >"$tmp/c2" &
y=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_gift_reader_credit('$u',2,'c1200000-0000-4000-8000-000000000002')->>'code';" >"$tmp/spend" &
z=$!
wait "$x"; wait "$y"; wait "$z"
c="$(cat "$tmp/c1")"
s="$(cat "$tmp/spend")"
[[ "$c" == "$(cat "$tmp/c2")" ]]
case "$c:$s" in internal_corrected:not_enough_credit|review_required:credit_gifted) ;; *) echo "Unexpected correction/spend results: $c:$s"; exit 1;; esac
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from public.artales_economic_correction_cases where order_id='$o';")" == 1 ]]
balance="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select sum(amount) from public.reader_credit_ledger where user_id='$u' and credit_type='at_credit';")"
count="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from public.reader_credit_ledger where user_id='$u' and metadata ? 'correction_case_id';")"
case "$c:$balance:$count" in internal_corrected:0:1|review_required:3:0) ;; *) echo "Inconsistent correction/spend state"; exit 1;; esac
echo "PASS: concurrent correction replay and customer spend ($c/$s)"
