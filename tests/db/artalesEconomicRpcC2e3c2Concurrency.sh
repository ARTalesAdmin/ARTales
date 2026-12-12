#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
w=22222222-2222-4222-8222-222222222222
q(){ psql -X -v ON_ERROR_STOP=1 -Atq -c "$1"; }
s(){ q "set role service_role; $1"; }
for mode in cancel spend; do
  if [[ "$mode" == cancel ]]; then u=c5820000-0000-4000-8000-000000000001; else u=c5820000-0000-4000-8000-000000000002; fi
  q "insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values('$u','reader',true,now(),'race-mixed-$mode@example.invalid','en');"
  s "insert into public.reader_credit_ledger(user_id,amount,source) values('$u',1,'promo');"
  o="$(s "select public.artales_create_manual_qr_order('$u','c2e3c2-race-$mode','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
  [[ "$o" =~ ^[0-9a-f-]{36}$ ]]
  [[ "$(s "select public.artales_fulfill_verified_payment('$o','manual_qr','c2e3c2-race-$mode',500,'EUR','$a')->>'code';")" == fulfilled ]]
  [[ "$(s "select public.activate_reader_membership_with_credits('$u','basic',2,2,0,false,gen_random_uuid())->>'code';")" == activated ]]
  c="$(s "select public.artales_open_economic_correction('$o','$a','payment_failure')->>'case_id';")"
  f="$(s "select public.artales_publish_reconciliation_offer('$a','$c','review-race-offer-582')->>'offer_id';")"
  [[ "$f" =~ ^[0-9a-f-]{36}$ ]]
  [[ "$(s "select public.artales_choose_reconciliation('$u','$f','unwind_review')->>'choice';")" == unwind_review ]]
  s "select public.artales_confirm_membership_unwind('$a','$c','$f','review-race-cancel-a')->>'code';" >"$tmp/a" &
  x=$!
  if [[ "$mode" == cancel ]]; then
    s "select public.artales_confirm_membership_unwind('$a','$c','$f','review-race-cancel-b')->>'code';" >"$tmp/b" &
  else
    s "select public.use_member_online_unlock('$u','$w')->>'code';" >"$tmp/b" &
  fi
  y=$!
  wait "$x"; wait "$y"
  result="$(cat "$tmp/a"):$(cat "$tmp/b")"
  if [[ "$mode" == cancel ]]; then
    case "$result" in membership_cancelled:unwind_conflict|unwind_conflict:membership_cancelled) ;; *) echo "Unexpected competing cancellation $result"; exit 1;; esac
  else
    case "$result" in
      stale_offer:member_unlock_used)
        [[ "$(q "select count(*) from artales_economic_private.at_allocation_returns where user_id='$u';")" == 0 ]]
        [[ "$(s "select public.artales_read_effective_reader_access('$u','$w')->>'direct_access';")" == true ]]
        newf="$(s "select public.artales_publish_reconciliation_offer('$a','$c','review-race-offer-new')->>'offer_id';")"
        [[ "$newf" =~ ^[0-9a-f-]{36}$ && "$newf" != "$f" ]]
        [[ "$(s "select public.artales_confirm_membership_unwind('$a','$c','$newf','review-race-new-cancel')->>'code';")" == consent_required ]]
        [[ "$(s "select public.artales_choose_reconciliation('$u','$newf','unwind_review')->>'choice';")" == unwind_review ]]
        [[ "$(s "select public.artales_confirm_membership_unwind('$a','$c','$newf','review-race-new-cancel')->>'code';")" == membership_cancelled ]] ;;
      membership_cancelled:not_enough_member_unlocks) ;;
      *) echo "Unexpected spend/cancel outcome $result"; exit 1;;
    esac
    [[ "$(s "select public.artales_read_effective_reader_access('$u','$w')->>'direct_access';")" == false ]]
  fi
  [[ "$(q "select count(*) from artales_economic_private.reconciliation_membership_unwinds where case_id='$c';")" == 1 ]]
  [[ "$(q "select coalesce(sum(quantity),0) from artales_economic_private.at_allocation_returns where user_id='$u';")" == 1 ]]
  [[ "$(q "select count(*) from public.artales_inbox_messages where user_id='$u' and delivery_key like 'care:membership-cancel:%';")" == 1 ]]
  [[ "$(s "select public.artales_read_wallet_totals('$u')->>'available_at_credit';")" == 1 ]]
  [[ "$(s "select public.artales_read_wallet_totals('$u')->>'member_unlock_balance';")" == 0 ]]
done
echo 'PASS: mixed cancellation concurrent replay/conflict and member spend vs cancellation, exact return and fresh consent'
