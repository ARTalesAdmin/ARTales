begin;
set local role service_role;
do $$
declare
  o uuid:='c1400000-0000-4000-8000-000000000002';
  a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c1000000-0000-4000-8000-000000000002';
  r jsonb;
begin
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','synthetic-new-proof',500,'EUR',a);
  if r->>'code' is distinct from 'reconciliation_required' then raise exception 'Legacy order was not held for review: %',r; end if;
  r:=public.artales_open_economic_correction(o,a,'fraud');
  if r->>'code' is distinct from 'review_required' or r->>'reversed_at_credit' is distinct from '0'
  then raise exception 'Unproven legacy correction was not held: %',r; end if;
  if (select count(*) from public.reader_credit_ledger where metadata->>'order_id'=o::text)<>1
    or (select sum(amount) from public.reader_credit_ledger where user_id=u and credit_type='at_credit')<>3
    or not exists(select 1 from public.orders where id=o and status='fulfilled' and payment_status='paid' and provider_payment_id is null)
  then raise exception 'Legacy payment or credit facts were changed'; end if;
  raise notice 'PASS: historical payment and consumed credits preserved without fabricated provenance';
end;
$$;
reset role;
rollback;
