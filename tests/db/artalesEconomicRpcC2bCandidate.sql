-- C2b isolated candidate: immutable funding-to-benefit references and member
-- allowance allocation. No production migration. Run as one transaction after C2a.
lock table public.profiles in exclusive mode;
lock table public.reader_credit_ledger,public.reader_member_unlock_ledger,public.reader_entitlements in share row exclusive mode;
do $$
begin
  if exists(select 1 from public.reader_member_unlock_ledger group by user_id having sum(amount)<0) then
    raise exception 'C2b cutover requires nonnegative historical member allowance' using errcode='23514';
  end if;
end;
$$;
-- Member unlock ledger remains its own sole allowance authority. The evidence
-- follows the same opening/registered FIFO design, not an additional AT wallet.
create table artales_economic_private.member_legacy_opening (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  quantity bigint not null check(quantity>=0),
  captured_at timestamptz not null default clock_timestamp()
);
create table artales_economic_private.member_emissions (
  emission_id uuid primary key references public.reader_member_unlock_ledger(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  allocation_order bigint generated always as identity unique,
  unique(emission_id,user_id)
);
create table artales_economic_private.member_allocations (
  debit_id uuid not null references public.reader_member_unlock_ledger(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emission_id uuid,
  legacy_user_id uuid references artales_economic_private.member_legacy_opening(user_id) on delete cascade,
  quantity bigint not null check(quantity>0),
  unique nulls not distinct(debit_id,emission_id),
  foreign key(emission_id,user_id) references artales_economic_private.member_emissions(emission_id,user_id) on delete cascade,
  check((emission_id is not null and legacy_user_id is null) or
        (emission_id is null and legacy_user_id is not null and legacy_user_id=user_id))
);
create index member_emissions_wallet_order_idx on artales_economic_private.member_emissions(user_id,allocation_order);
create index member_allocations_emission_idx on artales_economic_private.member_allocations(emission_id);
create index member_allocations_legacy_idx on artales_economic_private.member_allocations(legacy_user_id);
alter table artales_economic_private.member_legacy_opening enable row level security;
alter table artales_economic_private.member_emissions enable row level security;
alter table artales_economic_private.member_allocations enable row level security;
revoke all on artales_economic_private.member_legacy_opening,artales_economic_private.member_emissions,artales_economic_private.member_allocations from public,anon,authenticated,service_role;
revoke all on sequence artales_economic_private.member_emissions_allocation_order_seq from public,anon,authenticated,service_role;
grant select on artales_economic_private.member_legacy_opening,artales_economic_private.member_emissions,artales_economic_private.member_allocations to service_role;

insert into artales_economic_private.member_legacy_opening(user_id,quantity)
select user_id,sum(amount) from public.reader_member_unlock_ledger group by user_id having bool_or(amount<0);

-- In a wallet with no historical debit, all positive entries are demonstrably
-- unspent. This is classification, not a reconstruction of past allocations.
insert into artales_economic_private.member_emissions(emission_id,user_id)
select e.id,e.user_id from public.reader_member_unlock_ledger e
where e.amount>0
  and not exists(select 1 from artales_economic_private.member_legacy_opening l where l.user_id=e.user_id)
order by e.created_at,e.id;

-- Return NULL for unclassified/mismatched sources. No mutable balance column.
create function artales_economic_private.member_emission_remaining(p_emission_id uuid,p_user_id uuid)
returns bigint language sql security invoker set search_path=pg_catalog
as $$
  select (e.amount::numeric-coalesce((select sum(a.quantity)
      from artales_economic_private.member_allocations a where a.emission_id=b.emission_id),0))::bigint
    from artales_economic_private.member_emissions b
    join public.reader_member_unlock_ledger e on e.id=b.emission_id and e.user_id=b.user_id
    where b.emission_id=p_emission_id and b.user_id=p_user_id
      and e.amount>0
$$;
revoke execute on function artales_economic_private.member_emission_remaining(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.member_emission_remaining(uuid,uuid) to service_role;


create function public.artales_guard_member_allowance()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare available bigint;
begin
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Member allowance requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id=new.user_id and (new.amount>=0 or is_active) for update;
  if not found then raise exception 'Invalid member allowance account' using errcode='23514'; end if;
  if new.amount<0 then
    if new.source<>'online_unlock_spend' or new.amount<>-1 then
      raise exception 'Member allowance correction requires separate policy' using errcode='23514';
    end if;
    select coalesce(sum(amount),0) into available from public.reader_member_unlock_ledger where user_id=new.user_id;
    if available < -(new.amount::bigint) then raise exception 'Insufficient member allowance' using errcode='23514'; end if;
  elsif new.source='online_unlock_spend' then
    raise exception 'Invalid member unlock spend' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_member_allowance() from public,anon,authenticated,service_role;
create trigger artales_member_allowance_guard before insert on public.reader_member_unlock_ledger
for each row execute function public.artales_guard_member_allowance();
-- Permit FK SET NULL for a deleted work; keep original work identity in
-- immutable metadata on every new funded unlock.
create function public.artales_guard_member_ledger_update()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if row(new.id,new.user_id,new.amount,new.source,new.created_at,new.metadata)
    is distinct from row(old.id,old.user_id,old.amount,old.source,old.created_at,old.metadata)
  then raise exception 'Member allowance ledger facts are immutable' using errcode='23514'; end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_member_ledger_update() from public,anon,authenticated,service_role;
create trigger artales_member_ledger_update_guard before update on public.reader_member_unlock_ledger
for each row execute function public.artales_guard_member_ledger_update();
revoke delete,truncate on public.reader_member_unlock_ledger from public,anon,authenticated,service_role;
revoke insert,update,delete,truncate on public.reader_credit_ledger,public.reader_member_unlock_ledger from public,anon,authenticated;

-- Private evidence writer: no callable SECURITY DEFINER RPC. It runs only as
-- part of a guarded ledger INSERT under the shared account lock.
create function artales_economic_private.allocate_member_entry()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
declare
  need bigint;
  available bigint;
  take bigint;
  b record;
begin
  if new.amount=0 then return new; end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Member allowance allocation requires READ COMMITTED' using errcode='25000';
  end if;
  -- Repeat the account lock explicitly, in the same order as C1b.
  perform 1 from public.profiles where id=new.user_id for update;
  if not found then raise exception 'Member allowance allocation account missing' using errcode='23514'; end if;
  if new.amount>0 then
    insert into artales_economic_private.member_emissions(emission_id,user_id) values(new.id,new.user_id);
    return new;
  end if;
  need:=-(new.amount::bigint);
  if new.source<>'online_unlock_spend' or new.amount<>-1 then
    raise exception 'Unrecognized member allowance debit' using errcode='23514';
  end if;
  -- Oldest value first: consume uncertain opening pool before registered
  -- emissions. Do not equate opening consumption with any historical issuance.
  select (l.quantity::numeric-coalesce((select sum(a.quantity)
       from artales_economic_private.member_allocations a where a.legacy_user_id=l.user_id),0))::bigint
    into available from artales_economic_private.member_legacy_opening l where l.user_id=new.user_id;
  if available<0 then raise exception 'Corrupt member opening allocation' using errcode='23514'; end if;
  if available>0 then
    take:=least(need,available);
    insert into artales_economic_private.member_allocations(debit_id,user_id,legacy_user_id,quantity)
      values(new.id,new.user_id,new.user_id,take);
    need:=need-take;
  end if;
  for b in select emission_id from artales_economic_private.member_emissions
    where user_id=new.user_id order by allocation_order
  loop
    exit when need=0;
    available:=artales_economic_private.member_emission_remaining(b.emission_id,new.user_id);
    if available is null or available<0 then
      raise exception 'Corrupt member emission allocation' using errcode='23514';
    end if;
    if available=0 then continue; end if;
    take:=least(need,available);
    insert into artales_economic_private.member_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,b.emission_id,take);
    need:=need-take;
  end loop;
  if need<>0 then raise exception 'Member allowance allocation coverage incomplete' using errcode='23514'; end if;
  return new;
end;
$$;
revoke execute on function artales_economic_private.allocate_member_entry() from public,anon,authenticated,service_role;
create trigger artales_allocate_member_entry after insert on public.reader_member_unlock_ledger
for each row execute function artales_economic_private.allocate_member_entry();

-- New paid claims carry immutable ledger-to-benefit IDs and reciprocal
-- current-grant funding markers. Reusing an entitlement ID never rewrites an
-- old debit or its historical grant evidence. Replay retains existing result.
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

  select coalesce(sum(amount), 0)
    into v_balance
  from public.reader_credit_ledger
  where user_id = p_user_id and credit_type = 'at_credit';

  if v_balance < 1 then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit', 'balance', v_balance);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
  order by created_at desc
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

create or replace function public.use_member_online_unlock(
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

  select coalesce(sum(amount), 0)
    into v_balance
  from public.reader_member_unlock_ledger
  where user_id = p_user_id;

  if v_balance < 1 then
    return jsonb_build_object('ok', false, 'code', 'not_enough_member_unlocks', 'balance', v_balance);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
  order by created_at desc
  limit 1;
  v_existing := v_entitlement_id is not null;
  if not v_existing then v_entitlement_id := gen_random_uuid(); end if;

  insert into public.reader_member_unlock_ledger (
    id,
    user_id,
    amount,
    source,
    related_work_id,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -1,
    'online_unlock_spend',
    p_work_id,
    'Member online unlock used.',
    jsonb_build_object(
      'kind', 'member_online_unlock_spend',
      'work_id', p_work_id,
      'economic_benefit_v1',jsonb_build_object('entitlement_id',v_entitlement_id,'granted_at',v_now)
    )
  );

  if v_existing then
    update public.reader_entitlements
      set source = 'subscription_monthly',
          granted_by_user_id = null,
          note = 'Permanent online reading unlocked with a member unlock.',
          is_active = true,
          starts_at = v_now,
          expires_at = null,
          metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object(
            'kind', 'member_online_unlock_spend',
            'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','member','debit_id',v_debit_id)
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
      'subscription_monthly',
      null,
      true,
      v_now,
      null,
      'Permanent online reading unlocked with a member unlock.',
      jsonb_build_object(
        'kind', 'member_online_unlock_spend',
        'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','member','debit_id',v_debit_id)
      )
    )
    returning id into v_entitlement_id;
  end if;

  return jsonb_build_object(
    'ok', true,
    'code', 'member_unlock_used',
    'work_id', p_work_id,
    'entitlement_id', v_entitlement_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - 1
  );
end;
$$;

-- Verify the economic result at commit, not by guessing from timestamps or
-- work IDs. This prevents a debit without its corresponding benefit, or a
-- debit linked to another account's grant. Old rows are not backfilled.
create function artales_economic_private.verify_funded_benefit()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  b jsonb := new.metadata->'economic_benefit_v1';
  funding jsonb;
  entitlement public.reader_entitlements%rowtype;
  allowance public.reader_member_unlock_ledger%rowtype;
  d public.reader_credit_ledger%rowtype;
  kind text := new.metadata->>'kind';
  allowance_id uuid;
begin
  if tg_table_name='reader_credit_ledger' then
    if new.credit_type<>'at_credit' or new.source<>'credit_spend' then return null; end if;
    funding:=jsonb_build_object('ledger','at','debit_id',new.id);
  else
    if new.source='membership_activation' then
      if new.amount<=0 or kind is distinct from 'membership_unlock_allowance' then
        raise exception 'Invalid membership allowance grant' using errcode='23514';
      end if;
      select * into d from public.reader_credit_ledger where id=(new.metadata->'economic_funding_v1'->>'debit_id')::uuid;
      if not found or d.user_id<>new.user_id or d.credit_type<>'at_credit' or d.source<>'credit_spend'
        or d.metadata->>'kind' is distinct from 'membership_activation'
        or d.metadata->'economic_benefit_v1'->>'allowance_id' is distinct from new.id::text
        or new.metadata->'economic_funding_v1' is distinct from jsonb_build_object('ledger','at','debit_id',d.id)
        or new.amount::text is distinct from d.metadata->'economic_request'->>'member_unlocks'
        or new.metadata->>'plan' is distinct from d.metadata->>'plan'
        or new.metadata->>'starts_at' is distinct from d.metadata->>'starts_at'
        or new.metadata->>'expires_at' is distinct from d.metadata->>'expires_at'
        then raise exception 'Member allowance has no matching funded membership' using errcode='23514'; end if;
      return null;
    end if;
    if new.source<>'online_unlock_spend' then return null; end if;
    funding:=jsonb_build_object('ledger','member','debit_id',new.id);
  end if;
  if new.amount>=0 or b is null or jsonb_typeof(b) is distinct from 'object' then
    raise exception 'Funded debit requires benefit identity' using errcode='23514';
  end if;
  select * into entitlement from public.reader_entitlements where id=(b->>'entitlement_id')::uuid;
  if not found or entitlement.user_id<>new.user_id or not entitlement.is_active
     or entitlement.metadata->'economic_funding_v1' is distinct from funding then
    raise exception 'Funded debit has no matching entitlement' using errcode='23514';
  end if;
  if tg_table_name='reader_credit_ledger' and kind='membership_activation' then
    if entitlement.entitlement_type<>'membership_access' or entitlement.work_id is not null
      or entitlement.source<>'subscription_monthly'
      or entitlement.metadata->>'plan' is distinct from new.metadata->>'plan'
      or entitlement.starts_at is distinct from (new.metadata->>'starts_at')::timestamptz
      or entitlement.expires_at is distinct from (new.metadata->>'expires_at')::timestamptz
      or entitlement.metadata->>'price_at' is distinct from (-(new.amount::bigint))::text
      or entitlement.metadata->>'member_unlocks' is distinct from new.metadata->'economic_request'->>'member_unlocks'
      then raise exception 'Funded membership terms mismatch' using errcode='23514'; end if;
    allowance_id:=(b->>'allowance_id')::uuid;
    if (new.metadata->'economic_request'->>'member_unlocks')::integer>0 then
      select * into allowance from public.reader_member_unlock_ledger where id=allowance_id;
      if not found or allowance.user_id<>new.user_id or allowance.source<>'membership_activation'
        or allowance.metadata->'economic_funding_v1' is distinct from funding
        or allowance.amount::text is distinct from new.metadata->'economic_request'->>'member_unlocks'
        then raise exception 'Funded membership allowance mismatch' using errcode='23514'; end if;
    elsif allowance_id is not null then raise exception 'Unexpected membership allowance' using errcode='23514'; end if;
  elsif (tg_table_name='reader_credit_ledger' and kind='online_unlock_spend')
     or (tg_table_name='reader_member_unlock_ledger' and kind='member_online_unlock_spend') then
    if new.amount<>-1 or entitlement.entitlement_type<>'online_read'
      or entitlement.source is distinct from (case when tg_table_name='reader_credit_ledger' then 'credit_spend' else 'subscription_monthly' end)
      or entitlement.work_id::text is distinct from new.metadata->>'work_id'
      or entitlement.expires_at is not null
      or entitlement.starts_at is distinct from (b->>'granted_at')::timestamptz
      then raise exception 'Funded unlock terms mismatch' using errcode='23514'; end if;
  else
    raise exception 'Unsupported funded debit benefit kind' using errcode='23514';
  end if;
  return null;
end;
$$;
revoke execute on function artales_economic_private.verify_funded_benefit() from public,anon,authenticated,service_role;
create constraint trigger artales_at_benefit_integrity after insert on public.reader_credit_ledger
deferrable initially deferred for each row execute function artales_economic_private.verify_funded_benefit();
create constraint trigger artales_member_benefit_integrity after insert on public.reader_member_unlock_ledger
deferrable initially deferred for each row execute function artales_economic_private.verify_funded_benefit();

-- No broad public function grants. Inherited grants are also checked.
do $$
declare r text; t text; f regprocedure;
begin
  foreach r in array array['anon','authenticated','service_role'] loop
    if has_function_privilege(r,'artales_economic_private.allocate_member_entry()','EXECUTE')
      or has_function_privilege(r,'artales_economic_private.verify_funded_benefit()','EXECUTE')
      or has_table_privilege(r,'public.reader_member_unlock_ledger','DELETE,TRUNCATE') then
      raise exception 'Unexpected member ledger/evidence privilege for %',r;
    end if;
    foreach t in array array['member_legacy_opening','member_emissions','member_allocations'] loop
      if has_table_privilege(r,'artales_economic_private.'||t,'INSERT,UPDATE,DELETE,TRUNCATE')
        or (r<>'service_role' and has_table_privilege(r,'artales_economic_private.'||t,'SELECT'))
        or (r='service_role' and not has_table_privilege(r,'artales_economic_private.'||t,'SELECT')) then
        raise exception 'Unexpected member evidence privilege for % on %',r,t;
      end if;
    end loop;
  end loop;
  foreach f in array array[
    'public.activate_reader_membership_with_credits(uuid,text,integer,integer,integer,boolean,uuid)'::regprocedure,
    'public.use_at_credit_online_unlock(uuid,uuid)'::regprocedure,
    'public.use_member_online_unlock(uuid,uuid)'::regprocedure,
    'artales_economic_private.member_emission_remaining(uuid,uuid)'::regprocedure
  ] loop
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
      or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected funded RPC ACL: %',f; end if;
  end loop;
end;
$$;
