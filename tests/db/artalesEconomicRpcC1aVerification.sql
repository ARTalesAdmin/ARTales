-- C1a candidate acceptance; synthetic IDs only.
do $$
declare r text;
begin
  foreach r in array array['anon','authenticated'] loop
    execute format('set local role %I',r);
    begin
      perform public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000001','manual_qr','proof-one',500,'EUR','c1000000-0000-4000-8000-000000000001');
      raise exception 'Expected permission denial: %',r;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
end;
$$;
set role service_role;
do $$
declare
  a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c1000000-0000-4000-8000-000000000002';
  o uuid:='c2000000-0000-4000-8000-000000000001';
  r jsonb;
  original jsonb;
begin
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','proof-one',500,'EUR',u);
  if r->>'code' is distinct from 'invalid_actor' then raise exception 'Non-admin accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','proof-one',500,'EUR','c1000000-0000-4000-8000-000000000004');
  if r->>'code' is distinct from 'invalid_actor' then raise exception 'Inactive admin accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','proof-one',499,'EUR',a);
  if r->>'code' is distinct from 'payment_terms_mismatch' then raise exception 'Amount mismatch accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','proof-one',500,'CZK',a);
  if r->>'code' is distinct from 'payment_terms_mismatch' then raise exception 'Currency mismatch accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment(o,'other','proof-one',500,'EUR',a);
  if r->>'code' is distinct from 'payment_terms_mismatch' then raise exception 'Provider mismatch accepted: %',r; end if;
  if exists(select 1 from public.reader_credit_ledger where user_id=u) then raise exception 'Rejected request issued credit'; end if;
  original:=public.artales_fulfill_verified_payment(o,'manual_qr','proof-one',500,'EUR',a);
  if original->>'code' is distinct from 'fulfilled' or original->>'issued_at_credit' is distinct from '5'
    or not exists(select 1 from public.reader_credit_ledger where id=(original->>'emission_id')::uuid
       and user_id=u and amount=5 and metadata->>'order_id'=o::text and metadata->>'emission_kind'='purchase')
    or not exists(select 1 from public.orders where id=o and status='fulfilled' and payment_status='paid' and provider_payment_id='proof-one')
    or not exists(select 1 from public.order_items where order_id=o and fulfillment_status='fulfilled') then
    raise exception 'Top-up did not settle atomically: %',original;
  end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','proof-one',500,'EUR',a);
  if r is distinct from original then raise exception 'Replay outcome changed'; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','different-proof',500,'EUR',a);
  if r->>'code' is distinct from 'payment_identity_conflict' then raise exception 'New identity accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000003','manual_qr','proof-one',500,'EUR',a);
  if r->>'code' is distinct from 'payment_identity_conflict' then raise exception 'Reused payment accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000002','manual_qr','proof-support',12500,'CZK',a);
  if r->>'code' is distinct from 'fulfilled' or r->>'issued_at_credit' is distinct from '0' or r->>'emission_id' is not null
    or (select count(*) from public.reader_credit_ledger where user_id=u)<>1 then raise exception 'Support issued AT: %',r; end if;
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000004','manual_qr','proof-cancelled',500,'EUR',a);
  if r->>'code' is distinct from 'invalid_order_state' then raise exception 'Cancelled order accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000005','manual_qr','proof-incomplete',500,'EUR',a);
  if r->>'code' is distinct from 'invalid_order_items' then raise exception 'Incomplete order accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000009','manual_qr','proof-legacy',500,'EUR',a);
  if r->>'code' is distinct from 'reconciliation_required' then raise exception 'Unproven legacy fulfillment replay accepted: %',r; end if;
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000010','manual_qr','proof-paid',500,'EUR',a);
  if r->>'code' is distinct from 'fulfilled' then raise exception 'Verified paid order not settled: %',r; end if;
  if (select coalesce(sum(amount),0) from public.reader_credit_ledger where user_id=u)<>10 then raise exception 'Unexpected AT balance'; end if;
  raise notice 'PASS: role, amount, currency, provider, emission, replay, conflict, support and state checks';
end;
$$;
reset role;
-- Fail after credit insertion and item update, at the final order write.
create function public.ci_c1a_reject_final_order() returns trigger language plpgsql as $$
begin
  if new.id='c2000000-0000-4000-8000-000000000006' and new.status='fulfilled' then
    raise exception 'CI injected final order failure' using errcode='23514';
  end if;
  return new;
end;
$$;
create trigger ci_c1a_reject_final_order before update on public.orders for each row execute function public.ci_c1a_reject_final_order();
set role service_role;
do $$
declare o uuid:='c2000000-0000-4000-8000-000000000006';
begin
  begin
    perform public.artales_fulfill_verified_payment(o,'manual_qr','proof-rollback',500,'EUR','c1000000-0000-4000-8000-000000000001');
    raise exception 'Expected injected failure';
  exception when check_violation then
    if sqlerrm<>'CI injected final order failure' then raise; end if;
  end;
  if exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=o::text)
    or not exists(select 1 from public.orders where id=o and status='pending_payment' and provider_payment_id is null)
    or not exists(select 1 from public.order_items where order_id=o and fulfillment_status='manual_required') then
    raise exception 'Partial writes survived rollback';
  end if;
end;
$$;
reset role;
drop trigger ci_c1a_reject_final_order on public.orders;
drop function public.ci_c1a_reject_final_order();
set role service_role;
do $$
declare r jsonb;
begin
  r:=public.artales_fulfill_verified_payment('c2000000-0000-4000-8000-000000000006','manual_qr','proof-rollback',500,'EUR','c1000000-0000-4000-8000-000000000001');
  if r->>'code' is distinct from 'fulfilled' then raise exception 'Rollback retry failed: %',r; end if;
  raise notice 'PASS: final write failure fully rolled back; retry succeeds once';
end;
$$;
reset role;
