-- C2d.1 isolated candidate. Requires C2c. No production migration.
-- A case is immutable; its proven remaining AT can be held, not confiscated.
-- No partial/automatic benefit revocation, external refund or replacement payment.
lock table public.profiles in exclusive mode;
lock table public.orders,public.reader_credit_ledger,public.artales_economic_correction_cases in share row exclusive mode;

create table public.artales_economic_correction_resolutions (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null unique references public.artales_economic_correction_cases(id),
  actor_id uuid not null,
  decision text not null check(decision='dismissed_after_review'),
  review_reference text not null check(review_reference ~ '^[A-Za-z0-9._:-]{8,100}$'),
  held_at_released bigint not null check(held_at_released>=0),
  created_at timestamptz not null default clock_timestamp()
);
-- Separate immutable decision; original case/order/payment/ledger not rewritten.
alter table public.artales_economic_correction_resolutions enable row level security;
revoke all on public.artales_economic_correction_resolutions from public,anon,authenticated,service_role;
grant select,insert on public.artales_economic_correction_resolutions to service_role;
create index artales_correction_emission_idx on public.artales_economic_correction_cases(emission_id)
  where outcome='review_required' and emission_id is not null;

-- The case itself is hold evidence. Scope only proven registry emissions of
-- the original order; no legacy pool, unrelated credits, or withdrawal hold.
-- Dismissal is an append-only event, not an update to a case or wallet.
create function artales_economic_private.at_emission_is_held(p_emission_id uuid,p_user_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
  select exists(
    select 1 from public.artales_economic_correction_cases c
    join public.orders o on o.id=c.order_id and o.user_id=p_user_id
      and o.status='fulfilled' and o.payment_status='paid'
    join public.reader_credit_ledger e on e.id=c.emission_id
    join artales_economic_private.at_emissions b on b.emission_id=e.id and b.user_id=e.user_id
    where c.emission_id=p_emission_id and e.user_id=p_user_id and e.credit_type='at_credit'
      and e.source='purchase' and e.amount>0 and e.metadata->>'order_id'=c.order_id::text
      and c.outcome='review_required' and c.reason in ('fraud','payment_failure','admin_error')
      and not exists(select 1 from public.artales_economic_correction_resolutions r where r.case_id=c.id)
  )
$$;
create function artales_economic_private.at_held_total(p_user_id uuid)
returns bigint language sql stable security invoker set search_path=pg_catalog
as $$
  select coalesce(sum(artales_economic_private.emission_remaining(b.emission_id,b.user_id)),0)::bigint
    from artales_economic_private.at_emissions b
    where b.user_id=p_user_id and artales_economic_private.at_emission_is_held(b.emission_id,b.user_id)
$$;
revoke execute on function artales_economic_private.at_emission_is_held(uuid,uuid),artales_economic_private.at_held_total(uuid)
  from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.at_emission_is_held(uuid,uuid),artales_economic_private.at_held_total(uuid)
  to service_role;

create or replace function public.artales_open_economic_correction(p_order_id uuid,p_actor_id uuid,p_reason text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c1_qr_rpc_scope'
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
    -- Establish issuance evidence for all reasons before policy selection.
    -- A customer withdrawal remains review-only; a failed payment can hold
    -- the proven remainder without imposing any unrelated account sanction.
    if v_order.status not in ('fulfilled','refunded') or v_order.payment_status not in ('paid','refunded','partially_refunded')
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
        -- Preserve the existing automatic full-reversal policy exactly.
        if p_reason in ('customer_withdrawal','payment_failure') then
          null; -- review-only below, but preserve proven emission identity
        elsif v_order.status<>'fulfilled' or v_order.payment_status<>'paid' then
          v_reason:='unproven_payment_or_fulfillment';
        elsif artales_economic_private.emission_remaining(v_emission.id,v_user_id) is distinct from v_emission.amount::bigint
           then v_reason:='allocation_or_consumption_review';
        else v_reversal_id:=gen_random_uuid(); v_quantity:=v_emission.amount;
        end if;
      end if;
    end if;
    if p_reason='customer_withdrawal' then v_reason:='withdrawal_policy_review';
    elsif p_reason='payment_failure' then v_reason:='replacement_payment_or_unwind_review'; end if;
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
    if new.source in ('credit_spend','contribution') then
      v_balance:=v_balance-artales_economic_private.at_held_total(new.user_id);
    end if;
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

create or replace function artales_economic_private.allocate_at_entry()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
declare
  need bigint;
  available bigint;
  take bigint;
  b record;
begin
  if new.credit_type<>'at_credit' or new.amount=0 then return new; end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'AT allocation requires READ COMMITTED' using errcode='25000';
  end if;
  -- Repeat the account lock explicitly, in the same order as C1b.
  perform 1 from public.profiles where id=new.user_id for update;
  if not found then raise exception 'AT allocation account missing' using errcode='23514'; end if;
  if new.amount>0 then
    insert into artales_economic_private.at_emissions(emission_id,user_id) values(new.id,new.user_id);
    return new;
  end if;
  need:=-(new.amount::bigint);
  if new.source='admin_adjustment' then
    -- C1b validates the original case/order/emission and magnitude. Never FIFO
    -- an administrative reversal: only its exact registered issuance may pay.
    available:=artales_economic_private.emission_remaining((new.metadata->>'reversed_emission_id')::uuid,new.user_id);
    if available is distinct from need then
      raise exception 'AT reversal emission is not entirely available' using errcode='23514';
    end if;
    insert into artales_economic_private.at_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,(new.metadata->>'reversed_emission_id')::uuid,need);
    return new;
  end if;
  if new.source not in ('credit_spend','contribution') then
    raise exception 'Unrecognized AT allocation debit' using errcode='23514';
  end if;
  -- Oldest value first: consume uncertain opening pool before registered
  -- emissions. Do not equate opening consumption with any historical issuance.
  select (l.quantity::numeric-coalesce((select sum(a.quantity)
       from artales_economic_private.at_allocations a where a.legacy_user_id=l.user_id),0))::bigint
    into available from artales_economic_private.at_legacy_opening l where l.user_id=new.user_id;
  if available<0 then raise exception 'Corrupt AT opening allocation' using errcode='23514'; end if;
  if available>0 then
    take:=least(need,available);
    insert into artales_economic_private.at_allocations(debit_id,user_id,legacy_user_id,quantity)
      values(new.id,new.user_id,new.user_id,take);
    need:=need-take;
  end if;
  for b in select emission_id from artales_economic_private.at_emissions
    where user_id=new.user_id order by allocation_order
  loop
    exit when need=0;
    if artales_economic_private.at_emission_is_held(b.emission_id,new.user_id) then continue; end if;
    available:=artales_economic_private.emission_remaining(b.emission_id,new.user_id);
    if available is null or available<0 then
      raise exception 'Corrupt AT emission allocation' using errcode='23514';
    end if;
    if available=0 then continue; end if;
    take:=least(need,available);
    insert into artales_economic_private.at_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,b.emission_id,take);
    need:=need-take;
  end loop;
  if need<>0 then raise exception 'AT allocation coverage incomplete' using errcode='23514'; end if;
  return new;
end;
$$;

create or replace function public.activate_reader_membership_with_credits(
  p_user_id uuid,
  p_tier text,
  p_price_at integer,
  p_member_unlocks integer,
  p_bonus_at integer,
  p_library_access boolean,
  p_request_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_existing_other text;
  v_plan public.membership_plans%rowtype;
  v_base_start timestamptz;
  v_starts_at timestamptz;
  v_expires_at timestamptz;
  v_request jsonb := jsonb_build_object('kind','membership_activation','tier',p_tier,'price_at',p_price_at,'member_unlocks',p_member_unlocks,'bonus_at',p_bonus_at,'library_access',p_library_access);
  v_previous jsonb;
  v_result jsonb;
  v_debit_id uuid := gen_random_uuid();
  v_entitlement_id uuid := gen_random_uuid();
  v_allowance_id uuid;
begin
  if p_tier is null or p_tier not in ('basic', 'plus', 'library') then
    return jsonb_build_object('ok', false, 'code', 'invalid_tier');
  end if;

  if p_price_at is null or p_price_at <= 0 then
    return jsonb_build_object('ok', false, 'code', 'invalid_price');
  end if;

  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  if p_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_id_required');
  end if;
  select metadata into v_previous
  from public.reader_credit_ledger
  where user_id = p_user_id and metadata ? 'economic_request_id'
    and metadata->>'economic_request_id' = p_request_id::text;
  if found then
    if v_previous->'economic_request' is distinct from v_request
       or v_previous->'economic_result' is null then
      return jsonb_build_object('ok', false, 'code', 'request_conflict');
    end if;
    return v_previous->'economic_result';
  end if;

  -- The existing wallet-cleanup migration mirrors founding AT values in the
  -- historical intro_price_eur field. Compare the server pricebook snapshot;
  -- do not convert currency or silently charge a different price.
  select * into v_plan
  from public.membership_plans
  where code = p_tier and is_active = true
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_tier');
  end if;
  if v_plan.intro_price_eur is distinct from p_price_at::numeric
     or v_plan.monthly_online_unlocks is distinct from p_member_unlocks
     or p_bonus_at is distinct from 0
     or v_plan.monthly_at_credits is distinct from 0
     or v_plan.unlimited_online_reading is distinct from p_library_access then
    return jsonb_build_object('ok', false, 'code', 'membership_terms_mismatch');
  end if;

  select coalesce(sum(amount), 0)
    into v_balance
  from public.reader_credit_ledger
  where user_id = p_user_id and credit_type = 'at_credit';
  v_balance:=v_balance-artales_economic_private.at_held_total(p_user_id);

  if v_balance < p_price_at then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit', 'balance', v_balance);
  end if;

  select metadata->>'plan'
    into v_existing_other
  from public.reader_entitlements
  where user_id = p_user_id
    and entitlement_type = 'membership_access'
    and is_active = true
    and coalesce(expires_at, v_now) > v_now
    and coalesce(metadata->>'plan', '') <> p_tier
  order by expires_at desc nulls last
  limit 1;

  if v_existing_other is not null then
    return jsonb_build_object('ok', false, 'code', 'other_membership_active', 'active_tier', v_existing_other);
  end if;

  select max(expires_at)
    into v_base_start
  from public.reader_entitlements
  where user_id = p_user_id
    and entitlement_type = 'membership_access'
    and is_active = true
    and coalesce(metadata->>'plan', '') = p_tier
    and expires_at > v_now;

  v_starts_at := greatest(v_now, coalesce(v_base_start, v_now));
  v_expires_at := v_starts_at + interval '30 days';

  if p_member_unlocks > 0 then v_allowance_id := gen_random_uuid(); end if;
  v_result := jsonb_build_object(
    'ok', true,
    'code', 'activated',
    'plan', p_tier,
    'starts_at', v_starts_at,
    'expires_at', v_expires_at,
    'price_at', p_price_at,
    'bonus_at', 0,
    'member_unlocks', p_member_unlocks,
    'entitlement_id', v_entitlement_id,
    'allowance_id', v_allowance_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - p_price_at
  );

  insert into public.reader_credit_ledger (
    id,
    user_id,
    amount,
    source,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -p_price_at,
    'credit_spend',
    'Membership activation: ' || p_tier,
    jsonb_build_object(
      'kind', 'membership_activation',
      'plan', p_tier,
      'period_days', 30,
      'starts_at', v_starts_at,
      'expires_at', v_expires_at,
      'bonus_at', 0,
      'bonus_policy', 'at_wallet_cleanup_v01013j',
      'economic_benefit_v1', jsonb_build_object('entitlement_id',v_entitlement_id,'allowance_id',v_allowance_id),
      'economic_request_id', p_request_id,
      'economic_request', v_request,
      'economic_result', v_result
    )
  );

  if p_member_unlocks > 0 then
    insert into public.reader_member_unlock_ledger (
      id,
      user_id,
      amount,
      source,
      note,
      metadata
    ) values (
      v_allowance_id,
      p_user_id,
      p_member_unlocks,
      'membership_activation',
      'Member online unlocks: ' || p_tier,
      jsonb_build_object(
        'kind', 'membership_unlock_allowance',
        'economic_funding_v1', jsonb_build_object('ledger','at','debit_id',v_debit_id),
        'plan', p_tier,
        'starts_at', v_starts_at,
        'expires_at', v_expires_at
      )
    );
  end if;

  insert into public.reader_entitlements (
    id,
    user_id,
    work_id,
    entitlement_type,
    source,
    is_active,
    starts_at,
    expires_at,
    note,
    metadata
  ) values (
    v_entitlement_id,
    p_user_id,
    null,
    'membership_access',
    'subscription_monthly',
    true,
    v_starts_at,
    v_expires_at,
    'Membership access: ' || p_tier,
    jsonb_build_object(
      'plan', p_tier,
      'price_at', p_price_at,
      'member_unlocks', p_member_unlocks,
      'bonus_at', 0,
      'library_access', p_library_access,
      'period_days', 30,
      'payment_model', 'at_wallet',
      'economic_funding_v1', jsonb_build_object('ledger','at','debit_id',v_debit_id)
    )
  );

  return v_result;
end;
$$;

create or replace function public.use_at_credit_online_unlock(
  p_user_id uuid,
  p_work_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_entitlement_id uuid;
  v_existing boolean;
  v_debit_id uuid := gen_random_uuid();
begin
  if p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true and role::text = 'reader'
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  perform 1 from public.works
  where id = p_work_id and status::text = 'published'
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- Recheck all-library access under the same lock, before taking payment.
  if exists (
    select 1 from public.reader_entitlements
    where user_id = p_user_id and entitlement_type = 'membership_access'
      and is_active = true and starts_at <= v_now
      and (expires_at is null or expires_at > v_now)
      and metadata->>'plan' = 'library'
  ) then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
    and is_active = true
    and starts_at <= v_now
    and (expires_at is null or expires_at > v_now)
  order by created_at desc
  limit 1;

  if v_entitlement_id is not null then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  -- A scheduled legitimate direct grant is not replaced or charged again.
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
  end if;

  select coalesce(sum(amount), 0)
    into v_balance
  from public.reader_credit_ledger
  where user_id = p_user_id and credit_type = 'at_credit';
  v_balance:=v_balance-artales_economic_private.at_held_total(p_user_id);

  if v_balance < 1 then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit', 'balance', v_balance);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
  order by is_active desc,created_at desc,id
  limit 1;
  v_existing := v_entitlement_id is not null;
  if not v_existing then v_entitlement_id := gen_random_uuid(); end if;

  insert into public.reader_credit_ledger (
    id,
    user_id,
    amount,
    source,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -1,
    'credit_spend',
    'Online reading unlock.',
    jsonb_build_object(
      'kind', 'online_unlock_spend',
      'work_id', p_work_id,
      'economic_benefit_v1',jsonb_build_object('entitlement_id',v_entitlement_id,'granted_at',v_now)
    )
  );

  if v_existing then
    update public.reader_entitlements
      set source = 'credit_spend',
          granted_by_user_id = null,
          note = 'Permanent online reading unlocked with 1 AT Credit.',
          is_active = true,
          starts_at = v_now,
          expires_at = null,
          metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object(
            'kind', 'online_unlock_spend',
            'price_at', 1,
            'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',v_debit_id)
          ),
          updated_at = v_now
    where id = v_entitlement_id;
  else
    insert into public.reader_entitlements (
      id,
      user_id,
      work_id,
      entitlement_type,
      source,
      granted_by_user_id,
      is_active,
      starts_at,
      expires_at,
      note,
      metadata
    ) values (
      v_entitlement_id,
      p_user_id,
      p_work_id,
      'online_read',
      'credit_spend',
      null,
      true,
      v_now,
      null,
      'Permanent online reading unlocked with 1 AT Credit.',
      jsonb_build_object(
        'kind', 'online_unlock_spend',
        'price_at', 1,
        'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',v_debit_id)
      )
    )
    returning id into v_entitlement_id;
  end if;

  return jsonb_build_object(
    'ok', true,
    'code', 'credit_unlock_used',
    'work_id', p_work_id,
    'entitlement_id', v_entitlement_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - 1
  );
end;
$$;

create or replace function public.artales_gift_reader_credit(p_user_id uuid, p_amount integer, p_request_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_request jsonb := jsonb_build_object('kind','credit_gift','amount',p_amount);
  v_previous jsonb;
  v_result jsonb;
begin
  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('ok', false, 'code', 'invalid_credit_gift');
  end if;
  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  if p_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_id_required');
  end if;
  select metadata into v_previous
  from public.reader_credit_ledger
  where user_id = p_user_id and metadata ? 'economic_request_id'
    and metadata->>'economic_request_id' = p_request_id::text;
  if found then
    if v_previous->'economic_request' is distinct from v_request
       or v_previous->'economic_result' is null then
      return jsonb_build_object('ok', false, 'code', 'request_conflict');
    end if;
    return v_previous->'economic_result';
  end if;

  select coalesce(sum(amount),0) into v_balance
  from public.reader_credit_ledger
  where user_id = p_user_id and credit_type = 'at_credit';
  v_balance:=v_balance-artales_economic_private.at_held_total(p_user_id);
  if v_balance < p_amount then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit');
  end if;
  v_result := jsonb_build_object('ok',true,'code','credit_gifted','balance_after',v_balance-p_amount);
  insert into public.reader_credit_ledger (user_id,credit_type,amount,source,note,metadata)
  values (p_user_id,'at_credit',-p_amount,'contribution','Dar kreditu projektu ARTales',
    jsonb_build_object('contribution_kind','artales_project_support','amount',p_amount,
      'economic_request_id',p_request_id,'economic_request',v_request,'economic_result',v_result));
  return v_result;
end;
$$;

create or replace function public.artales_read_wallet_totals(p_user_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with account as (
    select id from public.profiles where id=p_user_id and is_active
  ), at_totals as (
    select coalesce(sum(l.amount::numeric),0) as balance,
      coalesce(sum(-(l.amount::numeric)) filter(where l.source='contribution' and l.amount<0),0) as gifted
    from public.reader_credit_ledger l where l.user_id=p_user_id and l.credit_type='at_credit'
  ), member_totals as (
    select coalesce(sum(l.amount::numeric),0) as balance
    from public.reader_member_unlock_ledger l where l.user_id=p_user_id
  ), support as (
    select coalesce(sum(case
      when (o.metadata->>'base_amount_eur_cents') ~ '^[0-9]{1,18}$'
        then case when (o.metadata->>'base_amount_eur_cents')::numeric>0
          then (o.metadata->>'base_amount_eur_cents')::numeric
          when upper(o.currency)='EUR' and o.total_amount_cents>0 then o.total_amount_cents::numeric else 0 end
      when upper(o.currency)='EUR' and o.total_amount_cents>0 then o.total_amount_cents::numeric
      else 0 end),0) as minor
    from public.orders o where o.user_id=p_user_id and o.provider='manual_qr'
      and o.status='fulfilled' and o.metadata->>'checkout_kind'='support'
  )
  select coalesce((select jsonb_build_object('ok',true,
    'at_credit_balance',a.balance::text,
    'held_at_credit',h.quantity::text,'available_at_credit',(a.balance-h.quantity)::text,
    'member_unlock_balance',m.balance::text,
    'gifted_at',a.gifted::text,'patronage_total_at',floor(a.gifted+s.minor/100)::text,
    'membership',(select jsonb_build_object('starts_at',e.starts_at,'expires_at',e.expires_at,'metadata',e.metadata)
       from public.reader_entitlements e where e.user_id=p_user_id and e.entitlement_type='membership_access'
       and e.is_active and e.starts_at<=statement_timestamp() and (e.expires_at is null or e.expires_at>statement_timestamp())
       order by e.expires_at desc nulls last,e.id limit 1))
    from account cross join at_totals a cross join member_totals m cross join support s
      cross join lateral (select artales_economic_private.at_held_total(account.id) as quantity) h),
    jsonb_build_object('ok',false,'code','invalid_account'))
$$;

-- Guard the decision even for a direct trusted-service INSERT. The only
-- admitted resolution is human attestation after review that the original
-- payment/correction dispute is unfounded. A different payment or uncertain
-- original evidence is not dismissed by this path. No external cash effects.
create function public.artales_guard_correction_resolution()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  o public.orders%rowtype;
  e public.reader_credit_ledger%rowtype;
  v_user_id uuid;
  v_expected bigint;
begin
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Correction resolution requires READ COMMITTED' using errcode='25000';
  end if;
  select * into c from public.artales_economic_correction_cases where id=new.case_id;
  if not found or c.outcome<>'review_required' or c.reason='customer_withdrawal' or c.emission_id is null then
    raise exception 'Case not eligible for dismissal' using errcode='23514';
  end if;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if not found or v_user_id is null then raise exception 'Correction order missing' using errcode='23514'; end if;
  perform 1 from public.profiles where id in (new.actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin') then
    raise exception 'Invalid correction reviewer' using errcode='23514';
  end if;
  select * into o from public.orders where id=c.order_id for update;
  if not found or o.user_id is distinct from v_user_id or o.status<>'fulfilled' or o.payment_status<>'paid'
    or o.fulfilled_at is null or nullif(o.provider_payment_id,'') is null
    or o.metadata->>'economic_correction_case_id' is distinct from c.id::text
    or o.metadata->>'checkout_kind' is distinct from 'credit_topup'
    or not coalesce(o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,'provider',o.provider,
      'amount_minor',o.total_amount_cents,'currency',o.currency,'verification_method','admin_attestation'),false) then
    raise exception 'Original payment requires reconciliation' using errcode='23514';
  end if;
  select * into e from public.reader_credit_ledger where id=c.emission_id;
  if not found or e.user_id is distinct from v_user_id or e.credit_type<>'at_credit' or e.source<>'purchase'
    or e.amount<=0 or e.metadata->>'emission_kind' is distinct from 'purchase'
    or e.metadata->>'order_id' is distinct from o.id::text
    or not coalesce(o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id,
      'emission_id',e.id,'issued_at_credit',e.amount),false) then
    raise exception 'Original emission requires reconciliation' using errcode='23514';
  end if;
  v_expected:=artales_economic_private.emission_remaining(e.id,v_user_id);
  if v_expected is null or v_expected<0 or new.held_at_released is distinct from v_expected
    or not artales_economic_private.at_emission_is_held(e.id,v_user_id) then
    raise exception 'Disputed emission requires reconciliation' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_correction_resolution() from public,anon,authenticated,service_role;
create trigger artales_correction_resolution_guard before insert on public.artales_economic_correction_resolutions
for each row execute function public.artales_guard_correction_resolution();

create function public.artales_dismiss_economic_correction(p_case_id uuid,p_actor_id uuid,p_review_reference text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  v_user_id uuid;
  v_remaining bigint;
begin
  if p_case_id is null or p_actor_id is null or p_review_reference is null
    or p_review_reference !~ '^[A-Za-z0-9._:-]{8,100}$' then
    return jsonb_build_object('ok',false,'code','invalid_resolution_reference');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Correction resolution requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into c from public.artales_economic_correction_cases where id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','case_not_found'); end if;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=p_case_id;
  if found then
    if r.actor_id is distinct from p_actor_id or r.review_reference is distinct from p_review_reference then
      return jsonb_build_object('ok',false,'code','resolution_conflict');
    end if;
  else
    if c.outcome<>'review_required' or c.reason='customer_withdrawal' or c.emission_id is null
      or not artales_economic_private.at_emission_is_held(c.emission_id,v_user_id) then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    v_remaining:=artales_economic_private.emission_remaining(c.emission_id,v_user_id);
    if v_remaining is null or v_remaining<0 then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
    insert into public.artales_economic_correction_resolutions(case_id,actor_id,decision,review_reference,held_at_released)
      values(c.id,p_actor_id,'dismissed_after_review',p_review_reference,v_remaining) returning * into r;
  end if;
  return jsonb_build_object('ok',true,'code',r.decision,'case_id',r.case_id,'resolution_id',r.id,
    'held_at_released',r.held_at_released,'external_refund','not_performed');
end;
$$;

-- Read-only per-case dossier. Return historical debit references, not a
-- claim that mutable entitlement access is currently attributable/revocable.
-- No fabricated allocations for a legacy pool. No free-form notes or payment IDs.
create function public.artales_read_economic_correction(p_case_id uuid,p_actor_id uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  o public.orders%rowtype;
  e public.reader_credit_ledger%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  remaining bigint;
  held bigint:=0;
  provenance text:='no_proven_emission';
  v_allocations jsonb:='[]';
begin
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into c from public.artales_economic_correction_cases where id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','case_not_found'); end if;
  select * into o from public.orders where id=c.order_id;
  if not found or o.user_id is null or o.metadata->>'economic_correction_case_id' is distinct from c.id::text then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if c.emission_id is not null then
    select * into e from public.reader_credit_ledger where id=c.emission_id and user_id=o.user_id
      and credit_type='at_credit' and source='purchase' and amount>0 and metadata->>'order_id'=o.id::text;
    if not found then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
    remaining:=artales_economic_private.emission_remaining(e.id,e.user_id);
    provenance:=case when remaining is null then 'unclassified_history' else 'allocated' end;
    if remaining is not null then
      if remaining<0 or remaining>e.amount then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
      if artales_economic_private.at_emission_is_held(e.id,e.user_id) then held:=remaining; end if;
      select coalesce(jsonb_agg(jsonb_build_object(
        'debit_id',d.id,'source',d.source,'kind',d.metadata->>'kind',
        'allocated_at',a.quantity,'debit_at',-(d.amount::bigint),
        'entitlement_id',d.metadata->'economic_benefit_v1'->>'entitlement_id',
        'allowance_id',d.metadata->'economic_benefit_v1'->>'allowance_id',
        'member_claims',(select coalesce(jsonb_agg(jsonb_build_object('debit_id',m.id,'quantity',ma.quantity,
          'entitlement_id',m.metadata->'economic_benefit_v1'->>'entitlement_id') order by m.created_at,m.id),'[]'::jsonb)
          from artales_economic_private.member_allocations ma join public.reader_member_unlock_ledger m on m.id=ma.debit_id
          where ma.emission_id::text=d.metadata->'economic_benefit_v1'->>'allowance_id' and ma.user_id=e.user_id)
        ) order by d.created_at,d.id),'[]'::jsonb)
        into v_allocations
        from artales_economic_private.at_allocations a join public.reader_credit_ledger d on d.id=a.debit_id
        where a.emission_id=e.id and a.user_id=e.user_id;
    end if;
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=c.id;
  return jsonb_build_object('ok',true,'case_id',c.id,'order_id',c.order_id,'reason',c.reason,'original_outcome',c.outcome,
    'provenance',provenance,'emission_id',c.emission_id,'issued_at',e.amount,'remaining_at',remaining,'held_at',held,
    'allocations',v_allocations,'resolution_id',r.id,'resolution',r.decision,'review_reference',r.review_reference,
    'held_at_released',r.held_at_released,'resolved_at',r.created_at,'external_refund','not_performed',
    'can_dismiss',coalesce(c.outcome='review_required' and c.reason<>'customer_withdrawal' and r.id is null
      and remaining is not null and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.status='fulfilled' and o.payment_status='paid',false));
end;
$$;

do $$
declare f regprocedure;
begin
  foreach f in array array['public.artales_dismiss_economic_correction(uuid,uuid,text)'::regprocedure,
    'public.artales_read_economic_correction(uuid,uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
      or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected C2d RPC ACL: %',f; end if;
  end loop;
  if has_table_privilege('anon','public.artales_economic_correction_resolutions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.artales_economic_correction_resolutions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.artales_economic_correction_resolutions','UPDATE,DELETE,TRUNCATE')
    or has_function_privilege('anon','artales_economic_private.at_held_total(uuid)','execute')
    or has_function_privilege('authenticated','artales_economic_private.at_held_total(uuid)','execute') then
    raise exception 'Unexpected C2d evidence ACL';
  end if;
end;
$$;
