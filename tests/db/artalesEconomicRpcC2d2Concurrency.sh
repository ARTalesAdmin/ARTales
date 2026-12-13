#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
b=c2630000-0000-4000-8000-000000000003
u=c2630000-0000-4000-8000-000000000001
v=c2630000-0000-4000-8000-000000000002
pid=manual_qr_sha256:$(printf '%064d' 7)
psql -X -v ON_ERROR_STOP=1 -Atq -c "insert into public.profiles(id,role,is_active) values('$u','reader',true),('$v','reader',true),('$b','admin',true);"
o="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_create_manual_qr_order('$u','c2d2-race-a','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
p="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_create_manual_qr_order('$v','c2d2-race-b','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
[[ "$o" =~ ^[0-9a-f-]{36}$ && "$p" =~ ^[0-9a-f-]{36}$ ]]
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$o','manual_qr','c2d2-race-original',500,'EUR','$a')->>'code';")" == fulfilled ]]
q="$(psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_open_economic_correction('$o','$a','payment_failure')->>'case_id';")"
[[ "$q" =~ ^[0-9a-f-]{36}$ ]]
# Distinct actors and wallets: not serialized merely by an admin profile lock.
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_settle_economic_correction('$q','$a','replacement_verified','review-race-001','$pid',500,'EUR')->>'code';" >"$tmp/r" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$p','manual_qr','$pid',500,'EUR','$b')->>'code';" >"$tmp/o" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/r"):$(cat "$tmp/o")" in replacement_verified:payment_identity_conflict|payment_identity_conflict:fulfilled) ;; *) echo 'Inconsistent cross-wallet identity race'; exit 1;; esac
[[ "$(psql -X -v ON_ERROR_STOP=1 -Atq -c "select count(*) from artales_economic_private.payment_identity_registry where provider='manual_qr' and fingerprint=encode(sha256(convert_to('$pid','UTF8')),'hex');")" == 1 ]]
echo 'PASS: replacement/original payment identity race across distinct wallets and actors'
