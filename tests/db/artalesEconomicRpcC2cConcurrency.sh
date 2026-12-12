#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
e=c2400000-0000-4000-8000-000000000001
u=c2430000-0000-4000-8000-000000000001
v=c2430000-0000-4000-8000-000000000002
z=c2430000-0000-4000-8000-000000000003
w=22222222-2222-4222-8222-222222222222
psql -X -v ON_ERROR_STOP=1 -Atq -c "insert into public.profiles(id,role,is_active) values('$u','reader',true),('$v','reader',true),('$z','reader',true);"
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; insert into public.reader_credit_ledger(user_id,amount,source) values('$u',5,'promo');"
# Manual vs paid: one active entitlement; no debit when manual wins.
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_grant_manual_online_read('$a','$u','$w','Race')->>'code';" >"$tmp/m" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.use_at_credit_online_unlock('$u','$w')->>'code';" >"$tmp/p" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/m"):$(cat "$tmp/p")" in granted:already_unlocked|already_granted:credit_unlock_used) ;; *) echo 'Inconsistent paid/manual race'; exit 1;; esac
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from public.reader_entitlements where user_id='$u' and work_id='$w' and is_active;")" == 1 ]]
# Manual vs welcome: one outcome and no welcome consumption if manual wins.
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_grant_manual_online_read('$a','$v','$w','Race')->>'code';" >"$tmp/mw" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_claim_welcome_unlock('$v','$w')->>'code';" >"$tmp/w" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/mw"):$(cat "$tmp/w")" in granted:already_unlocked|already_granted:welcome_claimed) ;; *) echo 'Inconsistent welcome/manual race'; exit 1;; esac
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from public.reader_entitlements where user_id='$v' and work_id='$w' and is_active;")" == 1 ]]
# Simultaneous approve/reject, only one committed review.
q="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_request_online_read_grant('$e','$z','$w','Race')->>'request_id';")"
[[ "$q" =~ ^[0-9a-f-]{36}$ ]]
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_review_entitlement_request('$a','$q','approved','Race')->>'code';" >"$tmp/a" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_review_entitlement_request('$a','$q','rejected','Race')->>'code';" >"$tmp/r" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/a"):$(cat "$tmp/r")" in approved:request_already_reviewed|request_already_reviewed:rejected) ;; *) echo 'Inconsistent request decision race'; exit 1;; esac
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select (status='approved')::int=(select count(*) from public.reader_entitlements where user_id='$z' and work_id='$w' and is_active) from public.reader_entitlement_requests where id='$q';")" == t ]]
echo 'PASS: C2c paid/manual, welcome/manual and approve/reject concurrency'
