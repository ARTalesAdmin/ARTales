#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
u=c2230000-0000-4000-8000-000000000001
a=c1000000-0000-4000-8000-000000000001
psql -X -v ON_ERROR_STOP=1 -Atq -c "insert into public.profiles(id,role,is_active) values('$u','reader',true);"
# Two emissions; two simultaneous 4-AT spends can never over-allocate a
# single emission even when crossing batch boundaries.
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; insert into public.reader_credit_ledger(user_id,amount,source) values('$u',3,'promo'),('$u',5,'promo');"
for n in 2 3; do
  psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_gift_reader_credit('$u',4,'c2230000-0000-4000-8000-00000000000$n')->>'code';" >"$tmp/$n" &
  if [[ "$n" == 2 ]]; then x=$!; else y=$!; fi
done
wait "$x"; wait "$y"
[[ "$(cat "$tmp/2")" == credit_gifted && "$(cat "$tmp/3")" == credit_gifted ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from artales_economic_private.at_allocations where user_id='$u';")" == 3 ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select sum(amount) from public.reader_credit_ledger where user_id='$u';")" == 0 ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from artales_economic_private.at_emissions b where b.user_id='$u' and artales_economic_private.emission_remaining(b.emission_id,b.user_id)<>0;")" == 0 ]]
echo 'PASS: C2 concurrent FIFO spends, exact coverage, no source over-allocation'
# Same account gets a fresh paid emission. Correction vs spend may win either
# way, but the result must agree with exact allocation evidence.
o="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_create_manual_qr_order('$u','c2a-race','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
[[ "$o" =~ ^[0-9a-f-]{36}$ ]]
e="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$o','manual_qr','c2a-race-proof',500,'EUR','$a')->>'emission_id';")"
[[ "$e" =~ ^[0-9a-f-]{36}$ ]]
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_open_economic_correction('$o','$a','fraud')->>'code';" >"$tmp/c" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_gift_reader_credit('$u',2,'c2230000-0000-4000-8000-000000000004')->>'code';" >"$tmp/s" &
y=$!
wait "$x"; wait "$y"
rem="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select artales_economic_private.emission_remaining('$e','$u');")"
case "$(cat "$tmp/c"):$(cat "$tmp/s"):$rem" in
  internal_corrected:not_enough_credit:0|review_required:credit_gifted:3) ;;
  *) echo 'Inconsistent C2 exact reversal/spend race'; exit 1;;
esac
echo 'PASS: C2 exact-emission correction vs spend after prior debits'
