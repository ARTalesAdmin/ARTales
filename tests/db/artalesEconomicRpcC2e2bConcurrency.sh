#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
b=c5420000-0000-4000-8000-000000000003
u=c5420000-0000-4000-8000-000000000001
w=22222222-2222-4222-8222-222222222222
v=33333333-3333-4333-8333-333333333333
q(){ psql -X -v ON_ERROR_STOP=1 -Atq -c "$1"; }
q "insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values('$u','reader',true,now(),'race-pause@example.invalid','cs'),('$b','admin',true,now(),'race-pause-admin@example.invalid','en');"
o="$(q "set role service_role; select public.artales_create_manual_qr_order('$u','c2e2b-race','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
[[ "$o" =~ ^[0-9a-f-]{36}$ ]]
[[ "$(q "set role service_role; select public.artales_fulfill_verified_payment('$o','manual_qr','c2e2b-race-payment',500,'EUR','$a')->>'code';")" == fulfilled ]]
e="$(q "set role service_role; select public.activate_reader_membership_with_credits('$u','basic',2,2,0,false,gen_random_uuid())->>'entitlement_id';")"
[[ "$e" =~ ^[0-9a-f-]{36}$ ]]
[[ "$(q "set role service_role; select public.use_member_online_unlock('$u','$w')->>'code';")" == member_unlock_used ]]
c="$(q "set role service_role; select public.artales_open_economic_correction('$o','$a','payment_failure')->>'case_id';")"
[[ "$c" =~ ^[0-9a-f-]{36}$ ]]
# Race the last allowance against actual suspension. Either serialized
# outcome is allowed; neither may consume held value or remove an old book.
q "set role service_role; select public.artales_pause_membership('$a','$c','$e','review-race-pause')->>'code';" >"$tmp/p" &
x=$!
q "set role service_role; select public.use_member_online_unlock('$u','$v')->>'code';" >"$tmp/s" &
y=$!
wait "$x"; wait "$y"
[[ "$(cat "$tmp/p")" == pause_recorded ]]
p="$(q "select id from artales_economic_private.membership_pauses where case_id='$c'")"
[[ "$p" =~ ^[0-9a-f-]{36}$ ]]
case "$(cat "$tmp/s")" in
  member_unlock_used)
    [[ "$(q "set role service_role; select public.artales_read_wallet_totals('$u')->>'held_member_unlocks';")" == 0 ]]
    [[ "$(q "set role service_role; select public.artales_read_effective_reader_access('$u','$v')->>'direct_access';")" == true ]] ;;
  not_enough_member_unlocks)
    [[ "$(q "set role service_role; select public.artales_read_wallet_totals('$u')->>'held_member_unlocks';")" == 1 ]]
    [[ "$(q "set role service_role; select public.artales_read_effective_reader_access('$u','$v')->>'direct_access';")" == false ]] ;;
  *) echo 'Inconsistent pause/spend race'; exit 1;;
esac
[[ "$(q "set role service_role; select public.artales_read_wallet_totals('$u')->>'member_unlock_balance';")" == 0 ]]
[[ "$(q "set role service_role; select public.artales_read_effective_reader_access('$u','$w')->>'direct_access';")" == true ]]
[[ "$(q "set role service_role; select public.artales_dismiss_economic_correction('$c','$a','review-race-dismiss')->>'code';")" == dismissed_after_review ]]
# Two admins compete to resume. One immutable event; the other conflicts.
q "set role service_role; select public.artales_resume_membership('$a','$p','review-race-resume-a')->>'code';" >"$tmp/a" &
x=$!
q "set role service_role; select public.artales_resume_membership('$b','$p','review-race-resume-b')->>'code';" >"$tmp/b" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/a"):$(cat "$tmp/b")" in resume_recorded:resume_conflict|resume_conflict:resume_recorded) ;; *) echo 'Inconsistent resume race'; exit 1;; esac
[[ "$(q "select count(*) from artales_economic_private.membership_resumptions where pause_id='$p'")" == 1 ]]
[[ "$(q "select count(*) from public.artales_inbox_messages where user_id='$u' and delivery_key='membership:resume:$p'")" == 1 ]]
[[ "$(q "select (extract(epoch from (r.effective_end-r.effective_start))*1000000=p.remaining_us)::text from artales_economic_private.membership_resumptions r join artales_economic_private.membership_pauses p on p.id=r.pause_id where p.id='$p'")" == true ]]
echo 'PASS: concurrent final allowance vs pause and two-admin resumption'
