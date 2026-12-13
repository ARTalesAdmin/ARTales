-- C1 admission: use one migration transaction; abort on live state changes.
-- Lock writers before rechecking the cutover conditions, not just at PLAN time.
set local lock_timeout = '5s';
lock table public.purchase_intents, public.orders, public.order_items, public.reader_credit_ledger
  in share row exclusive mode;
do $$
begin
  if exists(select 1 from public.orders where provider='manual_qr' and
    (status not in ('cancelled','fulfilled','refunded') or (status='fulfilled' and payment_status<>'paid')))
  then raise exception 'C1 admission: outstanding QR order requires review'; end if;
  if exists(select 1 from public.purchase_intents where
    source_context in ('manual_qr_credit_topup','manual_qr_support') and status<>'converted')
  then raise exception 'C1 admission: incomplete QR intent requires review'; end if;
  if exists(select 1 from public.orders o where o.provider='manual_qr' and
    (select count(*) from public.order_items i where i.order_id=o.id)<>1)
  then raise exception 'C1 admission: QR order item count differs from one'; end if;
  if exists(select 1 from public.reader_credit_ledger where credit_type='at_credit'
    group by user_id having sum(amount)<0)
  then raise exception 'C1 admission: negative AT wallet requires review'; end if;
end;
$$;
