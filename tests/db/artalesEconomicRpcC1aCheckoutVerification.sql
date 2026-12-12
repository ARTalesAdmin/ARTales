-- C1a.2: synthetic checkout and pending lifecycle.
do $$
declare r text;
begin
  foreach r in array array['anon','authenticated'] loop
    execute format('set local role %I',r);
    begin
      perform public.artales_create_manual_qr_order('c1000000-0000-4000-8000-000000000002','denied-request','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
      raise exception 'Expected checkout denial';
    exception when insufficient_privilege then null;
    end;
    begin
      perform public.artales_manual_qr_pending_action('c2000000-0000-4000-8000-000000000005','c1000000-0000-4000-8000-000000000002','user_cancel');
      raise exception 'Expected pending action denial';
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
end;
$$;
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';
  a uuid:='c1000000-0000-4000-8000-000000000001';
  other uuid:='c1000000-0000-4000-8000-000000000003';
  r jsonb; o uuid; t text;
begin
  r:=public.artales_create_manual_qr_order(u,'checkout-one','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  if r->>'code' is distinct from 'order_created' or r->>'reused' is distinct from 'false' then raise exception 'Checkout failed: %',r; end if;
  o:=(r->>'order_id')::uuid;
  if not exists(select 1 from public.orders where id=o and user_id=u and status='pending_payment'
     and metadata->>'manual_qr_reference' ~ '^[0-9]{10}$')
     or not exists(select 1 from public.purchase_intents where metadata->>'order_id'=o::text and status='converted')
     or (select count(*) from public.order_items where order_id=o)<>1 then raise exception 'Incomplete checkout'; end if;
  r:=public.artales_create_manual_qr_order(u,'checkout-one','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  if r->>'reused' is distinct from 'true' or r->>'order_id' is distinct from o::text then raise exception 'Checkout replay failed: %',r; end if;
  r:=public.artales_create_manual_qr_order(u,'checkout-one','credit_topup','credit_10','DE','sepa_qr','EUR',1000,1000,10,'Synthetic');
  if r->>'code' is distinct from 'request_conflict' then raise exception 'Conflicting checkout accepted: %',r; end if;
  r:=public.artales_manual_qr_pending_action(o,other,'user_cancel');
  if r->>'code' is distinct from 'order_not_found' then raise exception 'Cross-account cancellation: %',r; end if;
  r:=public.artales_manual_qr_pending_action(o,u,'admin_cancel_pending');
  if r->>'code' is distinct from 'invalid_actor' then raise exception 'Non-admin cancellation accepted: %',r; end if;
  r:=public.artales_manual_qr_pending_action(o,u,'user_report');
  if r->>'code' is distinct from 'payment_reported' then raise exception 'Report failed: %',r; end if;
  select metadata->>'user_reported_paid_at' into t from public.orders where id=o;
  r:=public.artales_manual_qr_pending_action(o,u,'user_report');
  if t is null or not exists(select 1 from public.orders where id=o and metadata->>'user_reported_paid_at'=t
       and payment_status='pending' and status='pending_payment' and provider_payment_id is null)
       or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=o::text)
     then raise exception 'Report incorrectly confirmed or issued payment'; end if;
  r:=public.artales_manual_qr_pending_action(o,u,'user_cancel');
  if r->>'code' is distinct from 'cancelled' then raise exception 'Cancellation failed: %',r; end if;
  r:=public.artales_manual_qr_pending_action(o,u,'user_cancel');
  if r->>'code' is distinct from 'cancelled' or not exists(select 1 from public.order_items where order_id=o and fulfillment_status='failed')
     then raise exception 'Cancellation replay failed: %',r; end if;
  r:=public.artales_create_manual_qr_order(u,'checkout-one','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  if r->>'reused' is distinct from 'true' or r->>'order_id' is distinct from o::text then raise exception 'Terminal replay opened another order'; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','late-proof',500,'EUR',a);
  if r->>'code' is distinct from 'invalid_order_state' then raise exception 'Late payment reopened cancelled order: %',r; end if;

  r:=public.artales_create_manual_qr_order(u,'checkout-czk','support','support_5','CZ','cz_domestic_qr','CZK',12500,500,null,'Synthetic');
  o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','checkout-czk-proof',12500,'CZK',a);
  if r->>'code' is distinct from 'fulfilled' or r->>'emission_id' is not null then raise exception 'CZK support failed: %',r; end if;
  r:=public.artales_manual_qr_pending_action(o,a,'admin_cancel_pending');
  if r->>'code' is distinct from 'reconciliation_required' then raise exception 'Settled order cancelled through pending path: %',r; end if;
  r:=public.artales_manual_qr_pending_action(o,u,'user_cancel');
  if r->>'code' is distinct from 'not_pending' then raise exception 'User cancelled settled order: %',r; end if;
  r:=public.artales_create_manual_qr_order(u,'checkout-bad','support','support_5','DE','sepa_qr','EUR',499,500,null,'Synthetic');
  if r->>'code' is distinct from 'invalid_checkout_terms' then raise exception 'Bad terms accepted: %',r; end if;
  raise notice 'PASS: checkout graph, durable replay, term conflict, report, cancellation and settled-order protection';
end;
$$;
reset role;
-- Fail at the last insert and prove the intent and order roll back too.
create function public.ci_reject_checkout_item() returns trigger language plpgsql as $$
begin
  if new.title='CI injected checkout' then raise exception 'CI checkout item failure' using errcode='23514'; end if;
  return new;
end;
$$;
create trigger ci_reject_checkout_item before insert on public.order_items for each row execute function public.ci_reject_checkout_item();
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';
begin
  begin
    perform public.artales_create_manual_qr_order(u,'checkout-rollback','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'CI injected checkout');
    raise exception 'Expected checkout rollback';
  exception when check_violation then
    if sqlerrm<>'CI checkout item failure' then raise; end if;
  end;
  if exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'='checkout-rollback')
     or exists(select 1 from public.orders where metadata->>'idempotency_key'='checkout-rollback') then
    raise exception 'Checkout survived partial failure';
  end if;
end;
$$;
reset role;
drop trigger ci_reject_checkout_item on public.order_items;
drop function public.ci_reject_checkout_item();
-- Force exactly one QR collision in a test-only trigger. Sequence increments survive subtransaction rollback.
create sequence public.ci_qr_collision_seq;
grant usage on sequence public.ci_qr_collision_seq to service_role;
create function public.ci_force_qr_collision() returns trigger language plpgsql as $$
begin
  if new.metadata->>'idempotency_key'='checkout-collision' and nextval('public.ci_qr_collision_seq')=1 then
    new.metadata:=new.metadata||jsonb_build_object('manual_qr_reference',
       (select metadata->>'manual_qr_reference' from public.orders where metadata->>'idempotency_key'='checkout-one'));
  end if;
  return new;
end;
$$;
create trigger ci_force_qr_collision before insert on public.orders for each row execute function public.ci_force_qr_collision();
set role service_role;
do $$
declare r jsonb; u uuid:='c1000000-0000-4000-8000-000000000002';
begin
  r:=public.artales_create_manual_qr_order(u,'checkout-collision','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  if r->>'code' is distinct from 'order_created' or (select count(*) from public.purchase_intents where metadata->>'idempotency_key'='checkout-collision')<>1
     or (select count(*) from public.orders where metadata->>'idempotency_key'='checkout-collision')<>1 then
    raise exception 'Collision retry did not settle once: %',r;
  end if;
  r:=public.artales_create_manual_qr_order(u,'checkout-rollback','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  if r->>'code' is distinct from 'order_created' then raise exception 'Retry after rollback failed: %',r; end if;
  raise notice 'PASS: QR reference collision and atomic checkout rollback/retry';
end;
$$;
reset role;
drop trigger ci_force_qr_collision on public.orders;
drop function public.ci_force_qr_collision();
drop sequence public.ci_qr_collision_seq;
