-- Synthetic accounting report proof. No production data.
-- Fixed past dates are used only in fixtures; distinguish recorded payment from assertion.
insert into public.profiles(id,role,is_active) values ('c1000000-0000-4000-8000-000000000005','reader',true);
insert into public.orders(id,user_id,status,payment_status,provider,provider_payment_id,currency,subtotal_amount_cents,total_amount_cents,paid_at,fulfilled_at,metadata)
select ('c6000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 'c1000000-0000-4000-8000-000000000005'::uuid,
 case n when 3 then 'refunded' when 4 then 'cancelled' else 'fulfilled' end,
 case n when 3 then 'refunded' when 4 then 'failed' else 'paid' end,
 'manual_qr',case when n in (1,2,3,6) then 'ci-report-'||n else null end,
 case when n=2 then 'CZK' else 'EUR' end,
 case when n=2 then 12500 else 500 end,case when n=2 then 12500 else 500 end,
 case when n=4 then null else '2025-01-15T12:00:00Z'::timestamptz end,
 case when n=6 then '2024-12-31T23:00:00Z'::timestamptz when n=4 then null else '2025-01-15T12:00:00Z'::timestamptz end,
 jsonb_build_object('billing_country',case when n=2 then 'CZ' else 'DE' end,'checkout_kind','credit_topup')
 || case when n in (1,2,3,6) then jsonb_build_object(
 'economic_fulfillment_v1',jsonb_build_object('ok',true,'order_id',('c6000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid),
 'economic_payment_v1',jsonb_build_object('order_id',('c6000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,'provider','manual_qr',
 'currency',case when n=2 then 'CZK' else 'EUR' end,'amount_minor',case when n=2 then 12500 else 500 end,
 'verification_method','admin_attestation','seller_context','unclassified','environment','unclassified'))
 else '{}'::jsonb end
from generate_series(1,6) n;
-- Historical and later ledger flows. Existing A1 guard still applies.
insert into public.reader_credit_ledger(user_id,amount,source,created_at)
values ('c1000000-0000-4000-8000-000000000005',5,'promo','2024-12-30T12:00:00Z'),
 ('c1000000-0000-4000-8000-000000000005',20,'purchase','2025-01-03T12:00:00Z'),
 ('c1000000-0000-4000-8000-000000000005',-4,'credit_spend','2025-01-05T12:00:00Z'),
 ('c1000000-0000-4000-8000-000000000005',-1,'contribution','2025-01-06T12:00:00Z'),
 ('c1000000-0000-4000-8000-000000000005',3,'promo','2025-02-01T00:00:00Z');
do $$
declare r text;
begin
  foreach r in array array['anon','authenticated'] loop
    execute format('set local role %I',r);
    begin
      perform public.artales_economic_report('c1000000-0000-4000-8000-000000000001',2025,1);
      raise exception 'Expected report denial';
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
end;
$$;
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001'; r jsonb; y jsonb;
begin
  r:=public.artales_economic_report('c1000000-0000-4000-8000-000000000002',2025,1);
  if r->>'code' is distinct from 'invalid_actor' then raise exception 'Reader report accepted: %',r; end if;
  r:=public.artales_economic_report(a,2025,13);
  if r->>'code' is distinct from 'invalid_period' then raise exception 'Invalid period accepted'; end if;
  r:=public.artales_economic_report(a,2025,1);
  if r->>'ok' is distinct from 'true'
    or not (r->'money' @> '[{"evidence":"recorded_confirmation","currency":"EUR","orders":"3","amount_minor":"1500"}]'::jsonb)
    or not (r->'money' @> '[{"evidence":"recorded_confirmation","currency":"CZK","orders":"1","amount_minor":"12500"}]'::jsonb)
    or not (r->'money' @> '[{"evidence":"legacy_assertion","currency":"EUR","orders":"1","amount_minor":"500"}]'::jsonb)
    or jsonb_array_length(r->'money')<>3
    or r->'wallet'->>'opening_at' is distinct from '5'
    or r->'wallet'->>'positive_at' is distinct from '20'
    or r->'wallet'->>'negative_at' is distinct from '5'
    or r->'wallet'->>'closing_at' is distinct from '20'
    or r->'financial_values_unavailable'->'actual_refunds' is distinct from 'null'::jsonb
    or r->'financial_values_unavailable'->'fees' is distinct from 'null'::jsonb then
    raise exception 'Incorrect aggregation: %',r;
  end if;
  y:=public.artales_economic_report(a,2025,null);
  if y->'wallet'->>'closing_at' is distinct from '23' or y->'wallet'->>'positive_at' is distinct from '23' then
    raise exception 'Annual aggregation incorrect: %',y;
  end if;
  if r::text like '%ci-report-%' or r::text like '%c1000000-%' then raise exception 'Report leaked row identifiers'; end if;
  raise notice 'PASS: currency separation, recorded vs legacy evidence, Prague period, AT opening/closing, no fabricated refund/fees, restricted access';
end;
$$;
reset role;
