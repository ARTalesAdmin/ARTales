-- ARTales C1: atomically admit QR economic integrity and fence stale writers.
-- One PostgreSQL statement because native CLI 2.122.0 does not wrap this input in an explicit transaction.
DO $artales_c1_atomic$
BEGIN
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

-- C1a.1 candidate only: disposable PostgreSQL fixture, NOT a production migration.
-- Retain the existing order and AT ledger. A purchase ledger UUID identifies an emission.
create unique index artales_verified_provider_payment_uidx
  on public.orders(provider, provider_payment_id)
  where provider is not null and provider_payment_id is not null;
create unique index artales_order_at_issuance_uidx
  on public.reader_credit_ledger((metadata->>'order_id'))
  where credit_type='at_credit' and source='purchase' and metadata ? 'order_id';

create function public.artales_fulfill_verified_payment(
  p_order_id uuid, p_provider text, p_payment_id text,
  p_amount_cents integer, p_currency text, p_actor_id uuid
)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_user_id uuid;
  v_order public.orders%rowtype;
  v_item public.order_items%rowtype;
  v_kind text;
  v_credit_text text;
  v_credit integer;
  v_emission_id uuid;
  v_now timestamptz;
  v_result jsonb;
  v_constraint text;
begin
  if p_order_id is null or p_actor_id is null
    or p_provider is null or p_provider='' or p_provider<>btrim(p_provider)
    or p_payment_id is null or length(p_payment_id) not between 1 and 200
    or p_payment_id<>btrim(p_payment_id)
    or p_amount_cents is null or p_amount_cents<=0
    or p_currency is null or p_currency !~ '^[A-Z]{3}$' then
    return jsonb_build_object('ok',false,'code','invalid_payment_evidence');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;

  -- Only an authorized, active administrator may attest a payment in C1a.
  -- No automatic provider/webhook authority is granted by this candidate.
  if not exists(select 1 from public.profiles
      where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select user_id into v_user_id from public.orders where id=p_order_id;
  if not found or v_user_id is null then
    return jsonb_build_object('ok',false,'code','order_not_found');
  end if;
  -- Same account-row serialization as existing membership and debit RPCs.
  -- Sorted actor/account locks avoid cross-account lock inversions.
  perform 1 from public.profiles where id in (v_user_id,p_actor_id) order by id for update;
  if not exists(select 1 from public.profiles
      where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if not exists(select 1 from public.profiles where id=v_user_id and is_active) then
    return jsonb_build_object('ok',false,'code','invalid_account');
  end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or v_order.user_id is distinct from v_user_id then
    return jsonb_build_object('ok',false,'code','order_changed');
  end if;
  if v_order.provider is distinct from p_provider
    or v_order.total_amount_cents is distinct from p_amount_cents
    or v_order.currency is distinct from p_currency then
    return jsonb_build_object('ok',false,'code','payment_terms_mismatch');
  end if;
  if v_order.provider_payment_id is not null
    and v_order.provider_payment_id is distinct from p_payment_id then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  end if;
  if exists(select 1 from public.orders
      where provider=p_provider and provider_payment_id=p_payment_id and id<>p_order_id) then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  end if;
  if v_order.status='fulfilled' and v_order.payment_status='paid'
    and v_order.provider_payment_id=p_payment_id
    and v_order.metadata ? 'economic_fulfillment_v1' then
    v_result:=v_order.metadata->'economic_fulfillment_v1';
    if v_result->>'ok'='true' and v_result->>'order_id'=p_order_id::text then
      return v_result;
    end if;
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if v_order.status='fulfilled' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if v_order.metadata ? 'economic_correction_case_id' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if not ((v_order.status='pending_payment' and v_order.payment_status='pending')
       or (v_order.status='paid' and v_order.payment_status='paid'))
    or v_order.fulfilled_at is not null or v_order.cancelled_at is not null
    or v_order.metadata ? 'economic_fulfillment_v1' then
    return jsonb_build_object('ok',false,'code','invalid_order_state');
  end if;

  -- This increment supports the existing single-item top-up/support offers only.
  perform 1 from public.order_items where order_id=p_order_id for update;
  if (select count(*) from public.order_items where order_id=p_order_id)<>1 then
    return jsonb_build_object('ok',false,'code','invalid_order_items');
  end if;
  select * into strict v_item from public.order_items where order_id=p_order_id;
  v_kind:=v_order.metadata->>'checkout_kind';
  if v_kind is null or v_kind not in ('credit_topup','support')
    or v_item.product_type is distinct from v_kind
    or v_item.metadata->>'checkout_kind' is distinct from v_kind
    or v_item.quantity<>1
    or v_item.unit_amount_cents is distinct from p_amount_cents
    or v_item.total_amount_cents is distinct from p_amount_cents
    or v_item.currency is distinct from p_currency
    or v_order.subtotal_amount_cents is distinct from p_amount_cents
    or v_order.discount_amount_cents<>0
    or v_item.fulfillment_status not in ('manual_required','not_ready','pending')
    or v_item.entitlement_type is not null
    or v_item.product_id is not null or v_item.work_id is not null then
    return jsonb_build_object('ok',false,'code','invalid_order_terms');
  end if;
  if exists(select 1 from public.reader_credit_ledger
    where credit_type='at_credit' and source='purchase'
      and metadata->>'order_id'=p_order_id::text) then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  v_credit_text:=v_order.metadata->>'credit_amount';
  if v_kind='credit_topup' then
    if v_credit_text is null or v_credit_text !~ '^[1-9][0-9]{0,9}$'
      or jsonb_typeof(v_order.metadata->'credit_amount') is distinct from 'number'
      or v_item.metadata->'credit_amount' is distinct from v_order.metadata->'credit_amount' then
      return jsonb_build_object('ok',false,'code','invalid_credit_terms');
    end if;
    if v_credit_text::bigint>2147483647 then
      return jsonb_build_object('ok',false,'code','invalid_credit_terms');
    end if;
    v_credit:=v_credit_text::integer;
  elsif v_credit_text is not null or v_item.metadata->>'credit_amount' is not null then
    return jsonb_build_object('ok',false,'code','invalid_credit_terms');
  end if;

  v_now:=clock_timestamp();
  if v_kind='credit_topup' then
    insert into public.reader_credit_ledger(user_id,credit_type,amount,source,note,metadata)
    values(v_user_id,'at_credit',v_credit,'purchase','Verified payment AT issuance',
      jsonb_build_object('order_id',p_order_id,'payment_method',p_provider,
        'emission_version',1,'emission_kind','purchase',
        'fulfilled_by_user_id',p_actor_id,'fulfilled_at',v_now))
    returning id into v_emission_id;
  end if;
  v_result:=jsonb_build_object('ok',true,'code','fulfilled','order_id',p_order_id,
    'emission_id',v_emission_id,'issued_at_credit',coalesce(v_credit,0));
  update public.order_items set fulfillment_status='fulfilled',updated_at=v_now where id=v_item.id;
  update public.orders set provider_payment_id=p_payment_id,status='fulfilled',payment_status='paid',
    paid_at=coalesce(paid_at,v_now),fulfilled_at=v_now,updated_at=v_now,
    metadata=metadata||jsonb_build_object('economic_fulfillment_v1',v_result,
      'payment_verified_at',v_now,'payment_verified_by_user_id',p_actor_id,
      'economic_payment_v1',jsonb_build_object('order_id',p_order_id,'provider',p_provider,
        'amount_minor',p_amount_cents,'currency',p_currency,'verification_method','admin_attestation',
        'received_at',null,'seller_context','unclassified','environment','unclassified'))
    where id=p_order_id;
  return v_result;
exception when unique_violation then
  get stacked diagnostics v_constraint=constraint_name;
  -- PL/pgSQL exception subtransaction rolls back all writes before returning.
  if v_constraint='artales_verified_provider_payment_uidx' then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  elsif v_constraint='artales_order_at_issuance_uidx' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  raise;
end;
$$;
revoke execute on function public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)
  from public,anon,authenticated;
grant execute on function public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)
  to service_role;
do $$
declare f regprocedure:='public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)'::regprocedure;
begin
  if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
     or not has_function_privilege('service_role',f,'execute') then
    raise exception 'Unexpected effective C1a function permissions';
  end if;
end;
$$;

-- C1a.2: disposable candidate only; not a production migration.
-- Price/country selection is owned by the authenticated server checkout adapter.
create unique index artales_qr_checkout_request_uidx
  on public.orders(user_id,(metadata->>'idempotency_key'))
  where provider='manual_qr' and nullif(metadata->>'idempotency_key','') is not null;
create unique index artales_qr_reference_uidx
  on public.orders((metadata->>'manual_qr_reference'))
  where provider='manual_qr' and nullif(metadata->>'manual_qr_reference','') is not null;

create function public.artales_create_manual_qr_order(
  p_user_id uuid,p_request_key text,p_kind text,p_package_code text,
  p_country text,p_rail text,p_currency text,p_amount_cents integer,
  p_base_eur_cents integer,p_credit_amount integer,p_title text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_role text;
  v_order public.orders%rowtype;
  v_order_id uuid;
  v_intent_id uuid;
  v_reference text;
  v_message text;
  v_terms jsonb;
  v_metadata jsonb;
  v_constraint text;
  v_attempt integer;
begin
  if p_user_id is null or p_request_key is null
    or length(p_request_key) not between 8 and 120 or p_request_key<>btrim(p_request_key)
    or p_kind is null or p_kind not in ('credit_topup','support')
    or p_package_code is null or p_package_code !~ '^[a-z0-9_]{1,80}$'
    or p_country is null or p_country !~ '^[A-Z]{2}$'
    or p_amount_cents is null or p_amount_cents<=0
    or p_base_eur_cents is null or p_base_eur_cents<=0
    or p_title is null or length(btrim(p_title)) not between 1 and 200
    or (p_kind='credit_topup' and (p_credit_amount is null or p_credit_amount<=0))
    or (p_kind='support' and p_credit_amount is not null)
    or (p_country='CZ' and (p_rail is distinct from 'cz_domestic_qr' or p_currency is distinct from 'CZK'))
    or (p_country<>'CZ' and (p_rail is distinct from 'sepa_qr' or p_currency is distinct from 'EUR'
          or p_amount_cents<>p_base_eur_cents)) then
    return jsonb_build_object('ok',false,'code','invalid_checkout_terms');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  select role::text into v_role from public.profiles where id=p_user_id and is_active for update;
  if not found then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
  v_terms:=jsonb_build_object('checkout_method','manual_qr','checkout_kind',p_kind,
      'idempotency_key',p_request_key,'package_code',p_package_code,
      'billing_country',p_country,'payment_rail',p_rail,
      'base_amount_eur_cents',p_base_eur_cents,'credit_amount',p_credit_amount);
  select * into v_order from public.orders where user_id=p_user_id and provider='manual_qr'
     and nullif(metadata->>'idempotency_key','') is not null
     and metadata->>'idempotency_key'=p_request_key for update;
  if found then
    if not (v_order.metadata @> v_terms)
      or v_order.currency is distinct from p_currency
      or v_order.total_amount_cents is distinct from p_amount_cents then
      return jsonb_build_object('ok',false,'code','request_conflict');
    end if;
    if nullif(v_order.metadata->>'manual_qr_reference','') is null
      or (select count(*) from public.order_items where order_id=v_order.id)<>1
      or not exists(select 1 from public.order_items where order_id=v_order.id
        and product_type=p_kind and currency=p_currency and total_amount_cents=p_amount_cents and quantity=1
        and metadata->>'package_code'=p_package_code
        and metadata->>'credit_amount' is not distinct from p_credit_amount::text)
      or not exists(select 1 from public.purchase_intents i where i.id::text=v_order.provider_session_id
        and i.user_id=p_user_id and i.metadata->>'order_id'=v_order.id::text and i.status='converted') then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    -- The same request never opens a new order, even after payment or cancellation.
    return jsonb_build_object('ok',true,'code','order_created','order_id',v_order.id,'reused',true);
  end if;

  for v_attempt in 1..5 loop
    begin
      v_order_id:=gen_random_uuid();
      v_intent_id:=gen_random_uuid();
      v_reference:=lpad((floor(random()*9999999999+1)::bigint)::text,10,'0');
      v_message:=(case when p_kind='credit_topup' then 'ARTales kredit ' else 'ARTales podpora ' end)
        || upper(substr(replace(v_order_id::text,'-',''),1,10));
      v_metadata:=v_terms||jsonb_build_object('purchase_intent_id',v_intent_id,
        'tax_scope','eu_oss_launch_only','manual_qr_reference',v_reference,'manual_qr_message',v_message);
      insert into public.purchase_intents(id,user_id,status,source_context,user_role,metadata)
      values(v_intent_id,p_user_id,'converted',
        case when p_kind='credit_topup' then 'manual_qr_credit_topup' else 'manual_qr_support' end,
        v_role,v_terms||jsonb_build_object('order_id',v_order_id,'amount_cents',p_amount_cents,'currency',p_currency));
      insert into public.orders(id,user_id,status,payment_status,currency,subtotal_amount_cents,discount_amount_cents,
        total_amount_cents,provider,provider_session_id,metadata)
      values(v_order_id,p_user_id,'pending_payment','pending',p_currency,p_amount_cents,0,
        p_amount_cents,'manual_qr',v_intent_id::text,v_metadata);
      insert into public.order_items(order_id,product_type,title,quantity,unit_amount_cents,total_amount_cents,
        currency,fulfillment_status,metadata)
      values(v_order_id,p_kind,p_title,1,p_amount_cents,p_amount_cents,p_currency,
        case when p_kind='credit_topup' then 'manual_required' else 'not_ready' end,
        (v_terms-'idempotency_key')||jsonb_build_object('fulfillment_kind',case when p_kind='credit_topup' then 'credit_topup' else 'none' end));
      return jsonb_build_object('ok',true,'code','order_created','order_id',v_order_id,'reused',false);
    exception when unique_violation then
      get stacked diagnostics v_constraint=constraint_name;
      -- Entire attempt is rolled back, including intent. Retry reference only.
      if v_constraint='artales_qr_checkout_request_uidx' then
        return jsonb_build_object('ok',false,'code','request_conflict');
      elsif v_constraint<>'artales_qr_reference_uidx' then raise;
      end if;
    end;
  end loop;
  return jsonb_build_object('ok',false,'code','reference_unavailable');
end;
$$;

create function public.artales_manual_qr_pending_action(
  p_order_id uuid,p_actor_id uuid,p_action text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_user_id uuid;
  v_order public.orders%rowtype;
  v_actor_role text;
  v_now timestamptz;
  v_meta jsonb;
begin
  if p_order_id is null or p_actor_id is null or p_action is null
    or p_action not in ('user_report','user_cancel','admin_cancel_pending') then
    return jsonb_build_object('ok',false,'code','invalid_action');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  select user_id into v_user_id from public.orders where id=p_order_id and provider='manual_qr';
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','order_not_found'); end if;
  if p_action<>'admin_cancel_pending' and p_actor_id<>v_user_id then
    return jsonb_build_object('ok',false,'code','order_not_found');
  end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  select role::text into v_actor_role from public.profiles where id=p_actor_id and is_active;
  if not found or (p_action='admin_cancel_pending' and v_actor_role<>'admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into v_order from public.orders where id=p_order_id and provider='manual_qr' for update;
  if not found or v_order.user_id is distinct from v_user_id then
    return jsonb_build_object('ok',false,'code','order_changed');
  end if;
  if v_order.status='cancelled' and v_order.payment_status='failed'
    and v_order.metadata->>'pending_cancel_action'=p_action
    and v_order.metadata->>'pending_cancel_actor'=p_actor_id::text then
    return jsonb_build_object('ok',true,'code','cancelled');
  end if;
  if v_order.status<>'pending_payment' or v_order.payment_status<>'pending'
    or v_order.provider_payment_id is not null or v_order.paid_at is not null
    or v_order.fulfilled_at is not null or v_order.cancelled_at is not null then
    return jsonb_build_object('ok',false,'code',case when p_action='admin_cancel_pending'
      and (v_order.payment_status='paid' or v_order.status='fulfilled') then 'reconciliation_required' else 'not_pending' end);
  end if;
  perform 1 from public.order_items where order_id=p_order_id for update;
  if (select count(*) from public.order_items where order_id=p_order_id)<>1
    or not exists(select 1 from public.order_items where order_id=p_order_id and fulfillment_status in ('not_ready','pending','manual_required'))
    or exists(select 1 from public.reader_credit_ledger where source='purchase' and credit_type='at_credit' and metadata->>'order_id'=p_order_id::text) then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  v_now:=clock_timestamp();
  if p_action='user_report' then
    if nullif(v_order.metadata->>'user_reported_paid_at','') is null then
      update public.orders set metadata=metadata||jsonb_build_object('user_reported_paid_at',v_now),updated_at=v_now
        where id=p_order_id;
    end if;
    return jsonb_build_object('ok',true,'code','payment_reported');
  end if;
  v_meta:=jsonb_build_object('pending_cancel_action',p_action,'pending_cancel_actor',p_actor_id,
     'cancellation_reason',case when p_action='user_cancel' then 'user_cancelled' else 'admin_cancelled_pending' end);
  if p_action='user_cancel' then v_meta:=v_meta||jsonb_build_object('user_cancelled_at',v_now);
  else v_meta:=v_meta||jsonb_build_object('manual_cancelled_at',v_now,'manual_cancelled_by_user_id',p_actor_id); end if;
  update public.order_items set fulfillment_status='failed',updated_at=v_now where order_id=p_order_id;
  update public.orders set status='cancelled',payment_status='failed',cancelled_at=v_now,
    metadata=metadata||v_meta,updated_at=v_now where id=p_order_id;
  return jsonb_build_object('ok',true,'code','cancelled');
end;
$$;
revoke execute on function public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)
  from public,anon,authenticated;
grant execute on function public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text) to service_role;
revoke execute on function public.artales_manual_qr_pending_action(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.artales_manual_qr_pending_action(uuid,uuid,text) to service_role;
do $$
declare f regprocedure;
begin
  foreach f in array array[
    'public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)'::regprocedure,
    'public.artales_manual_qr_pending_action(uuid,uuid,text)'::regprocedure
  ] loop
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
      or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected C1a.2 ACL: %',f; end if;
  end loop;
end;
$$;

-- C1b isolated candidate: not a canonical migration.
-- A case is an internal decision/evidence, never evidence of cash refund.
create table public.artales_economic_correction_cases (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique,
  actor_id uuid not null,
  reason text not null check(reason in ('fraud','customer_withdrawal','payment_failure','admin_error')),
  outcome text not null check(outcome in ('internal_corrected','review_required')),
  review_reason text,
  emission_id uuid,
  reversal_id uuid unique,
  reversed_at_credit integer not null default 0 check(reversed_at_credit>=0),
  created_at timestamptz not null default clock_timestamp(),
  check((outcome='internal_corrected' and review_reason is null and emission_id is not null and reversal_id is not null and reversed_at_credit>0)
     or (outcome='review_required' and review_reason is not null and reversal_id is null and reversed_at_credit=0))
);
-- IDs are retained evidence, not cascading references. Retention and anonymization
-- rules must be approved before live commercial use. No personal notes here.
alter table public.artales_economic_correction_cases enable row level security;
revoke all on public.artales_economic_correction_cases from public,anon,authenticated,service_role;
grant select,insert on public.artales_economic_correction_cases to service_role;
create unique index artales_emission_reversal_uidx
  on public.reader_credit_ledger((metadata->>'reversed_emission_id'))
  where credit_type='at_credit' and source='admin_adjustment' and metadata ? 'reversed_emission_id';

-- Preserve A1 customer semantics and extend the same persistence boundary to
-- ALL AT insertions, including administrative reversals and positive emissions.
create or replace function public.artales_guard_customer_credit_debit()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_balance numeric;
begin
  if new.source in ('credit_spend','contribution') and (new.credit_type<>'at_credit' or new.amount>=0) then
    raise exception 'Invalid customer credit debit' using errcode='23514';
  end if;
  if new.credit_type<>'at_credit' then return new; end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic debit requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id=new.user_id
    and (new.source not in ('credit_spend','contribution') or is_active) for update;
  if not found then raise exception 'Inactive account for credit debit' using errcode='23514'; end if;
  if new.amount<0 then
    select coalesce(sum(amount::numeric),0) into v_balance from public.reader_credit_ledger
      where user_id=new.user_id and credit_type='at_credit';
    if v_balance < -(new.amount::numeric) then
      if new.source in ('credit_spend','contribution') then
        raise exception 'Insufficient balance for customer debit' using errcode='23514';
      end if;
      raise exception 'Insufficient balance for AT correction' using errcode='23514';
    end if;
    if new.source='admin_adjustment' then
      if not exists(
        select 1 from public.artales_economic_correction_cases c
        join public.reader_credit_ledger e on e.id=c.emission_id
        where c.id::text=new.metadata->>'correction_case_id'
          and c.outcome='internal_corrected' and c.reversal_id=new.id
          and c.order_id::text=new.metadata->>'order_id'
          and c.emission_id::text=new.metadata->>'reversed_emission_id'
          and e.user_id=new.user_id and e.credit_type='at_credit' and e.source='purchase'
          and e.amount=c.reversed_at_credit and e.amount::numeric=-(new.amount::numeric)
          and e.metadata->>'order_id'=c.order_id::text
      ) then raise exception 'AT correction requires original emission case' using errcode='23514'; end if;
    elsif new.source not in ('credit_spend','contribution') then
      raise exception 'Unrecognized negative AT operation' using errcode='23514';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_customer_credit_debit() from public,anon,authenticated,service_role;

-- No rewriting of balance/provenance facts. Preserve related_work_id FK SET NULL
-- and account-deletion cascade for separate retention/privacy review.
create function public.artales_guard_at_ledger_update()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if (old.credit_type='at_credit' or new.credit_type='at_credit') and
     row(new.id,new.user_id,new.credit_type,new.amount,new.source,new.created_at,new.metadata)
       is distinct from row(old.id,old.user_id,old.credit_type,old.amount,old.source,old.created_at,old.metadata)
  then raise exception 'AT ledger facts are immutable' using errcode='23514'; end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_at_ledger_update() from public,anon,authenticated,service_role;
create trigger artales_at_ledger_update_guard before update on public.reader_credit_ledger
for each row execute function public.artales_guard_at_ledger_update();
revoke delete on public.reader_credit_ledger from public,anon,authenticated,service_role;

create function public.artales_open_economic_correction(p_order_id uuid,p_actor_id uuid,p_reason text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_user_id uuid;
  v_order public.orders%rowtype;
  v_emission public.reader_credit_ledger%rowtype;
  v_case public.artales_economic_correction_cases%rowtype;
  v_reason text;
  v_emission_id uuid;
  v_reversal_id uuid;
  v_quantity integer:=0;
begin
  if p_order_id is null or p_actor_id is null or p_reason is null
    or p_reason not in ('fraud','customer_withdrawal','payment_failure','admin_error') then
    return jsonb_build_object('ok',false,'code','invalid_correction_reason');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select user_id into v_user_id from public.orders where id=p_order_id;
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','order_not_found'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or v_order.user_id is distinct from v_user_id then return jsonb_build_object('ok',false,'code','order_changed'); end if;
  select * into v_case from public.artales_economic_correction_cases where order_id=p_order_id;
  if found then
    if v_order.metadata->>'economic_correction_case_id' is distinct from v_case.id::text then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if v_case.reason<>p_reason then return jsonb_build_object('ok',false,'code','correction_reason_conflict'); end if;
  else
    if v_order.metadata ? 'economic_correction_case_id' then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if v_order.status not in ('paid','fulfilled','refunded')
      or v_order.payment_status not in ('paid','refunded','partially_refunded') then
      return jsonb_build_object('ok',false,'code','invalid_order_state');
    end if;
    -- Customer withdrawal is recorded only; C3 must establish entitlement and
    -- refund policy. Nonfraud failure likewise needs a choice to settle.
    if p_reason='customer_withdrawal' then v_reason:='withdrawal_policy_review';
    elsif p_reason='payment_failure' then v_reason:='replacement_payment_or_unwind_review';
    elsif v_order.status<>'fulfilled' or v_order.payment_status<>'paid'
      or v_order.fulfilled_at is null or nullif(v_order.provider_payment_id,'') is null
      or not coalesce(v_order.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',p_order_id),false)
      or not coalesce(v_order.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',p_order_id,'provider',v_order.provider,
          'amount_minor',v_order.total_amount_cents,'currency',v_order.currency,'verification_method','admin_attestation'),false)
      then v_reason:='unproven_payment_or_fulfillment';
    elsif v_order.metadata->>'checkout_kind' is distinct from 'credit_topup' then
      v_reason:='no_at_emission_to_reverse';
    else
      select * into v_emission from public.reader_credit_ledger where credit_type='at_credit' and source='purchase'
         and metadata->>'order_id'=p_order_id::text;
      if not found or v_emission.user_id is distinct from v_user_id or v_emission.amount<=0
        or v_emission.metadata->>'emission_kind' is distinct from 'purchase'
        or v_order.metadata->'economic_fulfillment_v1'->>'emission_id' is distinct from v_emission.id::text
        or v_order.metadata->'economic_fulfillment_v1'->>'issued_at_credit' is distinct from v_emission.amount::text then
        v_reason:='unproven_emission';
      else
        v_emission_id:=v_emission.id;
        -- Prior to C2 allocations, only an entirely debit-free wallet history
        -- proves this batch was never spent. Replenishment is NOT proof.
        if exists(select 1 from public.reader_credit_ledger where user_id=v_user_id and credit_type='at_credit' and amount<0)
           then v_reason:='allocation_or_consumption_review';
        else v_reversal_id:=gen_random_uuid(); v_quantity:=v_emission.amount;
        end if;
      end if;
    end if;
    insert into public.artales_economic_correction_cases(order_id,actor_id,reason,outcome,review_reason,emission_id,reversal_id,reversed_at_credit)
    values(p_order_id,p_actor_id,p_reason,case when v_reason is null then 'internal_corrected' else 'review_required' end,
      v_reason,v_emission_id,v_reversal_id,v_quantity) returning * into v_case;
    update public.orders set metadata=metadata||jsonb_build_object('economic_correction_case_id',v_case.id),updated_at=clock_timestamp()
      where id=p_order_id;
    if v_case.outcome='internal_corrected' then
      insert into public.reader_credit_ledger(id,user_id,credit_type,amount,source,note,metadata)
      values(v_case.reversal_id,v_user_id,'at_credit',-v_case.reversed_at_credit,'admin_adjustment','AT emission correction',
        jsonb_build_object('correction_case_id',v_case.id,'order_id',p_order_id,'reversed_emission_id',v_case.emission_id,'reason',p_reason));
    end if;
  end if;
  return jsonb_build_object('ok',true,'code',v_case.outcome,'case_id',v_case.id,'order_id',p_order_id,
    'review_reason',v_case.review_reason,'emission_id',v_case.emission_id,'reversal_id',v_case.reversal_id,
    'reversed_at_credit',v_case.reversed_at_credit,'external_refund','not_performed');
end;
$$;
revoke execute on function public.artales_open_economic_correction(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.artales_open_economic_correction(uuid,uuid,text) to service_role;
do $$
declare f regprocedure:='public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure;
begin
  if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
     or not has_function_privilege('service_role',f,'execute')
     or has_table_privilege('anon','public.artales_economic_correction_cases','select')
     or has_table_privilege('authenticated','public.artales_economic_correction_cases','select')
     or has_table_privilege('service_role','public.artales_economic_correction_cases','update')
     or has_table_privilege('service_role','public.artales_economic_correction_cases','delete')
     or has_table_privilege('service_role','public.reader_credit_ledger','delete') then
    raise exception 'Unexpected C1b effective privileges';
  end if;
end;
$$;

-- Disposable C1 cutover candidate; NOT a canonical production migration.
-- Fence stale direct QR writers. The service role remains trusted: this
-- function-scoped application_name is not an authentication boundary and is not
-- protection against arbitrary privileged SQL. No custom GUC or extra privilege.
-- PostgreSQL restores the previous application_name on function exit, including errors.
alter function public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)
  set application_name = 'artales_c1_qr_rpc_scope';
alter function public.artales_manual_qr_pending_action(uuid,uuid,text)
  set application_name = 'artales_c1_qr_rpc_scope';
alter function public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)
  set application_name = 'artales_c1_qr_rpc_scope';
alter function public.artales_open_economic_correction(uuid,uuid,text)
  set application_name = 'artales_c1_qr_rpc_scope';

create function public.artales_guard_qr_economic_write()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_qr boolean := false;
begin
  if current_user='service_role' and current_setting('application_name',true)='artales_c1_qr_rpc_scope' then return new; end if;
  if tg_table_name='orders' then
    v_qr:=new.provider='manual_qr';
    if tg_op='UPDATE' then v_qr:=coalesce(v_qr,false) or coalesce(old.provider='manual_qr',false); end if;
  elsif tg_table_name='order_items' then
    v_qr:=exists(select 1 from public.orders where id=new.order_id and provider='manual_qr');
    if tg_op='UPDATE' then
      v_qr:=v_qr or exists(select 1 from public.orders where id=old.order_id and provider='manual_qr');
    end if;
  elsif tg_table_name='purchase_intents' then
    v_qr:=new.source_context in ('manual_qr_credit_topup','manual_qr_support')
       or coalesce(new.metadata->>'checkout_method'='manual_qr',false);
    if tg_op='UPDATE' then
      v_qr:=coalesce(v_qr,false) or old.source_context in ('manual_qr_credit_topup','manual_qr_support')
       or coalesce(old.metadata->>'checkout_method'='manual_qr',false);
    end if;
  elsif tg_table_name='reader_credit_ledger' then
    v_qr:=new.credit_type='at_credit' and new.source='purchase' and
      (coalesce(new.metadata->>'payment_method'='manual_qr',false)
       or exists(select 1 from public.orders where id::text=new.metadata->>'order_id' and provider='manual_qr'));
  else
    raise exception 'Unexpected QR write guard relation' using errcode='23514';
  end if;
  if v_qr then raise exception 'QR economic write requires canonical RPC' using errcode='23514'; end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_qr_economic_write() from public,anon,authenticated,service_role;

-- Scope to economic columns, not unrelated FK SET NULL or account lifecycle.
-- Existing A1/C1b restrictions on credit ledger updates/deletes stay intact.
create trigger artales_qr_order_write_guard
before insert or update of provider,provider_session_id,provider_payment_id,status,payment_status,currency,
  subtotal_amount_cents,discount_amount_cents,total_amount_cents,paid_at,fulfilled_at,cancelled_at,metadata
on public.orders for each row execute function public.artales_guard_qr_economic_write();
create trigger artales_qr_item_write_guard
before insert or update of order_id,product_type,title,quantity,unit_amount_cents,total_amount_cents,
  currency,entitlement_type,fulfillment_status,metadata
on public.order_items for each row execute function public.artales_guard_qr_economic_write();
create trigger artales_qr_intent_write_guard
before insert or update of status,source_context,user_role,metadata
on public.purchase_intents for each row execute function public.artales_guard_qr_economic_write();
create trigger artales_qr_purchase_write_guard
before insert on public.reader_credit_ledger for each row execute function public.artales_guard_qr_economic_write();
END;
$artales_c1_atomic$;
