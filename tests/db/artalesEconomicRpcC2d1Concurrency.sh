#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
u=c2530000-0000-4000-8000-000000000001
a=c1000000-0000-4000-8000-000000000001
psql -X -v ON_ERROR_STOP=1 -Atq -c "insert into public.profiles(id,role,is_active) values('$u','reader',true);"
o="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_create_manual_qr_order('$u','c2d-race','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
[[ "$o" =~ ^[0-9a-f-]{36}$ ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$o','manual_qr','c2d-race-proof',500,'EUR','$a')->>'code';")" == fulfilled ]]
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_open_economic_correction('$o','$a','payment_failure')->>'case_id';" >"$tmp/c" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_gift_reader_credit('$u',2,'c2530000-0000-4000-8000-000000000002')->>'code';" >"$tmp/s" &
y=$!
wait "$x"; wait "$y"
q="$(cat "$tmp/c")"
[[ "$q" =~ ^[0-9a-f-]{36}$ ]]
totals="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select concat_ws(':',t->>'at_credit_balance',t->>'held_at_credit',t->>'available_at_credit') from (select public.artales_read_wallet_totals('$u') t) x;")"
case "$(cat "$tmp/s"):$totals" in credit_gifted:3:3:0|not_enough_credit:5:5:0) ;; *) echo 'Inconsistent hold/spend race'; exit 1;; esac
for n in 1 2; do
  psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_dismiss_economic_correction('$q','$a','race-review-001')->>'resolution_id';" >"$tmp/r$n" &
  if [[ "$n" == 1 ]]; then x=$!; else y=$!; fi
done
wait "$x"; wait "$y"
[[ "$(cat "$tmp/r1")" =~ ^[0-9a-f-]{36}$ && "$(cat "$tmp/r1")" == "$(cat "$tmp/r2")" ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from public.artales_economic_correction_resolutions where case_id='$q';")" == 1 ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select artales_economic_private.at_held_total('$u');")" == 0 ]]
echo 'PASS: C2d case/spend race and concurrent resolution replay'
