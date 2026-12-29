-- C6 read-only reporting; adapted from #394. No business data writes.
DO $artales_c6_atomic$
BEGIN
set local lock_timeout = '5s';
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261225193509') then raise exception 'C6 requires C3c'; end if;
create function public.artales_economic_report(p_actor_id uuid,p_year integer,p_month integer)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare
  v_from timestamptz;
  v_end timestamptz;
  v_cutoff timestamptz;
  v_date date;
  v_result jsonb;
begin
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if p_year is null or p_year not between 2000 and 2100
     or (p_month is not null and p_month not between 1 and 12) then
    return jsonb_build_object('ok',false,'code','invalid_period');
  end if;
  v_date:=make_date(p_year,coalesce(p_month,1),1);
  v_from:=v_date::timestamp at time zone 'Europe/Prague';
  v_end:=(v_date+case when p_month is null then interval '1 year' else interval '1 month' end) at time zone 'Europe/Prague';
  v_cutoff:=least(v_end,statement_timestamp());
  if v_cutoff<v_from then return jsonb_build_object('ok',false,'code','period_not_started'); end if;
  with classified as (
    select o.*,
      (o.fulfilled_at is not null and nullif(o.provider_payment_id,'') is not null
        and o.provider is not null and o.total_amount_cents>0
        and o.currency in ('CZK','EUR') and o.provider='manual_qr'
        and o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id)
        and o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,
          'provider',o.provider,'currency',o.currency,'amount_minor',o.total_amount_cents,
          'verification_method','admin_attestation')) is true as canonical
    from public.orders o
  ), money_rows as (
    select case when canonical then 'recorded_confirmation' else 'legacy_assertion' end as evidence,
      case when provider in ('manual_qr','stripe','paypal') then provider else 'unknown' end as provider,
      currency,
      case when metadata->>'billing_country' ~ '^[A-Z]{2}$' then metadata->>'billing_country' else 'unknown' end as billing_country,
      case when metadata->>'checkout_kind' in ('credit_topup','support') then metadata->>'checkout_kind' else 'unknown' end as kind,
      count(*)::text as orders,
      sum(total_amount_cents::numeric)::text as amount_minor
    from classified
    where total_amount_cents>=0 and currency ~ '^[A-Z]{3}$' and ((canonical and fulfilled_at>=v_from and fulfilled_at<v_cutoff)
       or (not canonical and paid_at>=v_from and paid_at<v_cutoff
          and (status in ('paid','fulfilled','refunded') or payment_status in ('paid','refunded','partially_refunded'))))
    group by 1,2,3,4,5
  ), refund_rows as (
    -- Refund events require an admin attestation, unique reference, date, currency and amount.
    -- Use the declared transaction date; do not infer refunds from order states or AT.
    select currency,count(*)::text as events,sum(amount_minor::numeric)::text as amount_minor
    from public.artales_customer_case_events
    where kind='refund' and occurred_on>=v_date
      and occurred_on<(v_end at time zone 'Europe/Prague')::date
      and occurred_on<=(v_cutoff at time zone 'Europe/Prague')::date
      and created_at<statement_timestamp()
    group by currency
  ), correction_rows as (
    select reason,outcome,count(*)::text as cases,sum(reversed_at_credit::numeric)::text as reversed_at
    from public.artales_economic_correction_cases
    where created_at>=v_from and created_at<v_cutoff
    group by reason,outcome
  ), flows as (
    select source,count(*)::text as entries,
      coalesce(sum(amount::numeric) filter(where amount>0),0)::text as positive_at,
      (-coalesce(sum(amount::numeric) filter(where amount<0),0))::text as negative_at
    from public.reader_credit_ledger
    where credit_type='at_credit' and created_at>=v_from and created_at<v_cutoff
    group by source
  ), wallet_totals as (
    select coalesce(sum(amount::numeric) filter(where created_at<v_from),0) as opening,
      coalesce(sum(amount::numeric) filter(where created_at<v_cutoff),0) as closing,
      coalesce(sum(amount::numeric) filter(where created_at>=v_from and created_at<v_cutoff and amount>0),0) as positive,
      -coalesce(sum(amount::numeric) filter(where created_at>=v_from and created_at<v_cutoff and amount<0),0) as negative
    from public.reader_credit_ledger where credit_type='at_credit'
  ), negative_wallets as (
    select user_id from public.reader_credit_ledger where credit_type='at_credit' and created_at<v_cutoff
    group by user_id having sum(amount::numeric)<0
  )
  select jsonb_build_object('ok',true,'version',1,'year',p_year,'month',p_month,
    'period_start',v_from,'period_end_exclusive',v_end,'cutoff_exclusive',v_cutoff,
    'timezone','Europe/Prague','money_basis','confirmation_recorded_at_not_bank_settlement',
    'money',coalesce((select jsonb_agg(to_jsonb(m) order by evidence,currency,provider,billing_country,kind) from money_rows m),'[]'::jsonb),
    'refund_basis','manual_attestation_occurred_on_not_bank_reconciliation',
    'refunds',coalesce((select jsonb_agg(to_jsonb(r) order by currency) from refund_rows r),'[]'::jsonb),
    'corrections',coalesce((select jsonb_agg(to_jsonb(c) order by reason,outcome) from correction_rows c),'[]'::jsonb),
    'wallet', (select jsonb_build_object('opening_at',opening::text,'closing_at',closing::text,
      'positive_at',positive::text,'negative_at',negative::text,
      'scope','all_at_ledger_including_legacy') from wallet_totals),
    'at_by_source',coalesce((select jsonb_agg(to_jsonb(f) order by source) from flows f),'[]'::jsonb),
    'quality',jsonb_build_object(
      'scope','all_orders_current_state_unless_noted',
      'legacy_payment_assertions_all_time',(select count(*)::text from classified where not canonical
        and (status in ('paid','fulfilled','refunded') or payment_status in ('paid','refunded','partially_refunded'))),
      'legacy_missing_payment_date_all_time',(select count(*)::text from classified where not canonical and paid_at is null
        and (status in ('paid','fulfilled','refunded') or payment_status in ('paid','refunded','partially_refunded'))),
      'legacy_invalid_amount_all_time',(select count(*)::text from classified where not canonical and (total_amount_cents is null or total_amount_cents<0) and (status in ('paid','fulfilled','refunded') or payment_status in ('paid','refunded','partially_refunded'))),
      'legacy_invalid_currency_all_time',(select count(*)::text from classified where not canonical and (currency is null or currency !~ '^[A-Z]{3}$') and (status in ('paid','fulfilled','refunded') or payment_status in ('paid','refunded','partially_refunded'))),
      'pending_qr_all_time',(select count(*)::text from classified where provider='manual_qr' and payment_status='pending' and status='pending_payment'),
      'refund_markers_all_time',(select count(*)::text from classified where status='refunded' or payment_status in ('refunded','partially_refunded')),
      'negative_wallets_at_cutoff',(select count(*)::text from negative_wallets),
      'unclassified_seller_or_environment_all_time',(select count(*)::text from classified where canonical)),
    'financial_values_unavailable',jsonb_build_object('bank_reconciled_receipts',null,'bank_reconciled_refunds',null,'costs',null,'fees',null,'payouts',null,'tax_due',null,'net_cash',null))
  into v_result;
  return v_result;
end;
$$;
revoke execute on function public.artales_economic_report(uuid,integer,integer) from public,anon,authenticated;
grant execute on function public.artales_economic_report(uuid,integer,integer) to service_role;
if has_function_privilege('anon','public.artales_economic_report(uuid,integer,integer)','execute') or has_function_privilege('authenticated','public.artales_economic_report(uuid,integer,integer)','execute') or not has_function_privilege('service_role','public.artales_economic_report(uuid,integer,integer)','execute') then raise exception 'Unexpected financial reporting ACL'; end if;
END;$artales_c6_atomic$;
