#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
q(){ psql -X -v ON_ERROR_STOP=1 -Atq -c "$1"; }
s(){ q "set role service_role; $1"; }
for mode in loss dismiss; do
  if [[ "$mode" == loss ]]; then u=c5920000-0000-4000-8000-000000000002; else u=c5920000-0000-4000-8000-000000000003; fi
  c="$(q "select c.id from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id where o.user_id='$u';")"
  [[ "$c" =~ ^[0-9a-f-]{36}$ ]]
  d="$(s "select public.artales_read_elapsed_membership_loss('$a','$c')->'quote'->>'review_digest';")"
  [[ "$d" =~ ^[0-9a-f]{64}$ ]]
  s "select public.artales_confirm_elapsed_membership_loss('$a','$c','review-race-loss-a',true,'$d')->>'code';" >"$tmp/a" &
  x=$!
  if [[ "$mode" == loss ]]; then
    s "select public.artales_confirm_elapsed_membership_loss('$a','$c','review-race-loss-b',true,'$d')->>'code';" >"$tmp/b" &
  else
    s "select public.artales_dismiss_economic_correction('$c','$a','review-race-dismiss')->>'code';" >"$tmp/b" &
  fi
  y=$!
  wait "$x"; wait "$y"
  result="$(cat "$tmp/a"):$(cat "$tmp/b")"
  if [[ "$mode" == loss ]]; then
    case "$result" in commercial_loss_accepted:loss_conflict|loss_conflict:commercial_loss_accepted) ;; *) echo "Unexpected competing loss $result"; exit 1;; esac
  else
    case "$result" in commercial_loss_accepted:resolution_conflict|manual_benefit_review:dismissed_after_review) ;; *) echo "Unexpected dismissal race $result"; exit 1;; esac
  fi
  n="$(q "select count(*) from artales_economic_private.elapsed_membership_losses where case_id='$c';")"
  r="$(q "select count(*) from public.artales_economic_correction_resolutions where case_id='$c';")"
  [[ "$((n+r))" == 1 ]]
  [[ "$(q "select count(*) from public.artales_inbox_messages where user_id='$u' and delivery_key like 'care:elapsed-membership-loss:%';")" == "$n" ]]
  [[ "$(s "select public.artales_read_wallet_totals('$u')->>'available_at_credit';")" == 0 ]]
  [[ "$(s "select artales_economic_private.care_case_economically_closed('$c');")" == t ]]
done
echo 'PASS: concurrent zero-remainder loss/replay and competing valid-payment dismissal, exactly one terminal decision'
