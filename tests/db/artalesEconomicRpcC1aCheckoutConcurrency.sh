#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
u=c1000000-0000-4000-8000-000000000002
a=c1000000-0000-4000-8000-000000000001
checkout() {
  psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_create_manual_qr_order('$u','$1','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';"
}
checkout checkout-concurrent >"$tmp/a" &
x=$!
checkout checkout-concurrent >"$tmp/b" &
y=$!
wait "$x"; wait "$y"
o="$(cat "$tmp/a")"
[[ "$o" =~ ^[0-9a-f-]{36}$ && "$o" == "$(cat "$tmp/b")" ]]
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_fulfill_verified_payment('$o','manual_qr','checkout-race-proof',500,'EUR','$a')->>'code';" >"$tmp/fulfill" &
x=$!
psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_manual_qr_pending_action('$o','$u','user_cancel')->>'code';" >"$tmp/cancel" &
y=$!
wait "$x"; wait "$y"
f="$(cat "$tmp/fulfill")"; c="$(cat "$tmp/cancel")"
case "$f:$c" in fulfilled:not_pending|invalid_order_state:cancelled) ;; *) echo "Unexpected race result: $f:$c"; exit 1;; esac
psql -X -v ON_ERROR_STOP=1 -c "do \$\$ begin
  if (select count(*) from public.orders where metadata->>'idempotency_key'='checkout-concurrent')<>1
     or (select count(*) from public.purchase_intents where metadata->>'idempotency_key'='checkout-concurrent')<>1
     or (select count(*) from public.order_items where order_id='$o')<>1 then raise exception 'Concurrent duplicate checkout'; end if;
  if not exists(select 1 from public.orders o join public.order_items i on i.order_id=o.id where o.id='$o' and
    ((o.status='fulfilled' and o.payment_status='paid' and i.fulfillment_status='fulfilled' and
      (select count(*) from public.reader_credit_ledger where metadata->>'order_id'=o.id::text)=1)
     or (o.status='cancelled' and o.payment_status='failed' and i.fulfillment_status='failed' and
      not exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=o.id::text)))) then
    raise exception 'Fulfillment/cancellation split state'; end if;
end \$\$;"
echo "PASS: concurrent checkout and fulfillment vs cancellation ($f/$c)"
