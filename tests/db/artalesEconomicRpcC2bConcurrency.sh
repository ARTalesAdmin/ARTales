#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
u=c2330000-0000-4000-8000-000000000001
w=22222222-2222-4222-8222-222222222222
psql -X -v ON_ERROR_STOP=1 -Atq -c "insert into public.profiles(id,role,is_active) values('$u','reader',true);"
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; insert into public.reader_credit_ledger(user_id,amount,source) values('$u',5,'promo'); insert into public.reader_member_unlock_ledger(user_id,amount,source) values('$u',1,'promo');"
# Exactly one independent access purchase, even across two payment models.
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.use_at_credit_online_unlock('$u','$w')->>'code';" >"$tmp/at" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.use_member_online_unlock('$u','$w')->>'code';" >"$tmp/member" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/at"):$(cat "$tmp/member")" in
  credit_unlock_used:already_unlocked|already_unlocked:member_unlock_used) ;;
  *) echo 'Inconsistent C2b concurrent unlock'; exit 1;;
esac
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from public.reader_entitlements where user_id='$u' and work_id='$w' and is_active;")" == 1 ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select (select count(*) from public.reader_credit_ledger where user_id='$u' and amount<0)+(select count(*) from public.reader_member_unlock_ledger where user_id='$u' and amount<0);")" == 1 ]]
echo 'PASS: C2b concurrent AT/member unlock, one debit and one funded entitlement'
