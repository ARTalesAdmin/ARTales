-- ARTales C2a-c: AT and member benefit provenance, complete balances and atomic grants.
-- One atomic statement, for native CLI 2.122.0; no historical allocation inference.
DO $artales_c2_atomic$
BEGIN
set local lock_timeout = '5s';
lock table public.profiles in exclusive mode;
lock table public.reader_credit_ledger,public.reader_member_unlock_ledger,public.reader_entitlements,public.reader_entitlement_requests in share row exclusive mode;
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261213073118')
  or not coalesce((select 'application_name=artales_c1_qr_rpc_scope'=any(proconfig) from pg_proc where oid='public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure),false)
then raise exception 'C2 requires applied C1 and its writer scope'; end if;
if exists(select 1 from public.reader_credit_ledger where credit_type='at_credit' group by user_id having sum(amount)<0)
  or exists(select 1 from public.reader_member_unlock_ledger group by user_id having sum(amount)<0)
then raise exception 'C2 requires nonnegative historical balances'; end if;
-- C2a isolated PG17 candidate. Not a production migration.
-- Requires C1b. Entire cutover and trigger install must run in one transaction.
-- Quiesce production writers before any separately authorized activation.
lock table public.profiles in exclusive mode;
lock table public.reader_credit_ledger in share row exclusive mode;
do $$
begin
  if exists(select 1 from public.reader_credit_ledger where credit_type='at_credit'
    group by user_id having sum(amount)<0) then
    raise exception 'C2 cutover requires nonnegative historical AT balances' using errcode='23514';
  end if;
end;
$$;

create schema artales_economic_private;
revoke all on schema artales_economic_private from public,anon,authenticated,service_role;
grant usage on schema artales_economic_private to service_role;

-- Immutable opening evidence, NOT another balance. Existing mixed history is
-- represented by its net AT at cutover, without allocating any past debit.
create table artales_economic_private.at_legacy_opening (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  quantity bigint not null check(quantity>=0),
  captured_at timestamptz not null default clock_timestamp()
);
create table artales_economic_private.at_emissions (
  emission_id uuid primary key references public.reader_credit_ledger(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  allocation_order bigint generated always as identity unique,
  unique(emission_id,user_id)
);
create table artales_economic_private.at_allocations (
  debit_id uuid not null references public.reader_credit_ledger(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emission_id uuid,
  legacy_user_id uuid references artales_economic_private.at_legacy_opening(user_id) on delete cascade,
  quantity bigint not null check(quantity>0),
  unique nulls not distinct(debit_id,emission_id),
  foreign key(emission_id,user_id) references artales_economic_private.at_emissions(emission_id,user_id) on delete cascade,
  check((emission_id is not null and legacy_user_id is null) or
        (emission_id is null and legacy_user_id is not null and legacy_user_id=user_id))
);
create index at_emissions_wallet_order_idx on artales_economic_private.at_emissions(user_id,allocation_order);
create index at_allocations_emission_idx on artales_economic_private.at_allocations(emission_id);
create index at_allocations_legacy_idx on artales_economic_private.at_allocations(legacy_user_id);
alter table artales_economic_private.at_legacy_opening enable row level security;
alter table artales_economic_private.at_emissions enable row level security;
alter table artales_economic_private.at_allocations enable row level security;
revoke all on all tables in schema artales_economic_private from public,anon,authenticated,service_role;
revoke all on all sequences in schema artales_economic_private from public,anon,authenticated,service_role;
grant select on all tables in schema artales_economic_private to service_role;

insert into artales_economic_private.at_legacy_opening(user_id,quantity)
select user_id,sum(amount) from public.reader_credit_ledger where credit_type='at_credit'
group by user_id having bool_or(amount<0);

-- In a wallet with no historical debit, all positive entries are demonstrably
-- unspent. This is classification, not a reconstruction of past allocations.
insert into artales_economic_private.at_emissions(emission_id,user_id)
select e.id,e.user_id from public.reader_credit_ledger e
where e.credit_type='at_credit' and e.amount>0
  and not exists(select 1 from artales_economic_private.at_legacy_opening l where l.user_id=e.user_id)
order by e.created_at,e.id;

-- Return NULL for unclassified/mismatched sources. No mutable balance column.
create function artales_economic_private.emission_remaining(p_emission_id uuid,p_user_id uuid)
returns bigint language sql security invoker set search_path=pg_catalog
as $$
  select (e.amount::numeric-coalesce((select sum(a.quantity)
      from artales_economic_private.at_allocations a where a.emission_id=b.emission_id),0))::bigint
    from artales_economic_private.at_emissions b
    join public.reader_credit_ledger e on e.id=b.emission_id and e.user_id=b.user_id
    where b.emission_id=p_emission_id and b.user_id=p_user_id
      and e.credit_type='at_credit' and e.amount>0
$$;
revoke execute on function artales_economic_private.emission_remaining(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.emission_remaining(uuid,uuid) to service_role;

-- The only evidence writer after cutover is this non-callable trigger, in a
-- non-exposed schema. Owner execution is narrowly needed to keep service_role
-- read-only on evidence. It takes no caller-controlled arguments or dynamic SQL.
-- C1b BEFORE INSERT has already locked this wallet and checked debit authority;
-- the AFTER trigger writes evidence in the same transaction, including direct
-- trusted service inserts and old RPC overloads. No external effects.
create function artales_economic_private.allocate_at_entry()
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
revoke execute on function artales_economic_private.allocate_at_entry() from public,anon,authenticated,service_role;
create trigger artales_allocate_at_entry after insert on public.reader_credit_ledger
for each row execute function artales_economic_private.allocate_at_entry();
-- TRUNCATE bypasses row triggers/RLS. Not a legitimate ledger writer.
revoke truncate on public.reader_credit_ledger from public,anon,authenticated,service_role;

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
        -- Only a registered, entirely available emission is reversible.
        -- An unclassified historical emission is not evidence.
        if artales_economic_private.emission_remaining(v_emission.id,v_user_id) is distinct from v_emission.amount::bigint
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
-- Existing C1b ACL retained by CREATE OR REPLACE. Verify effective grants.
do $$
declare t text; r text;
begin
  foreach r in array array['anon','authenticated','service_role'] loop
    if has_function_privilege(r,'artales_economic_private.allocate_at_entry()','EXECUTE')
       or has_table_privilege(r,'public.reader_credit_ledger','TRUNCATE') then
      raise exception 'Unexpected C2 trigger or ledger privilege for %',r;
    end if;
    foreach t in array array['at_legacy_opening','at_emissions','at_allocations'] loop
      if has_table_privilege(r,'artales_economic_private.'||t,'INSERT,UPDATE,DELETE,TRUNCATE')
        or (r<>'service_role' and has_table_privilege(r,'artales_economic_private.'||t,'SELECT'))
        or (r='service_role' and not has_table_privilege(r,'artales_economic_private.'||t,'SELECT')) then
        raise exception 'Unexpected C2 evidence privilege for % on %',r,t;
      end if;
    end loop;
  end loop;
  if has_schema_privilege('anon','artales_economic_private','USAGE')
     or has_schema_privilege('authenticated','artales_economic_private','USAGE')
     or has_function_privilege('anon','artales_economic_private.emission_remaining(uuid,uuid)','EXECUTE')
     or has_function_privilege('authenticated','artales_economic_private.emission_remaining(uuid,uuid)','EXECUTE')
     or not has_function_privilege('service_role','artales_economic_private.emission_remaining(uuid,uuid)','EXECUTE')
     or has_function_privilege('anon','public.artales_open_economic_correction(uuid,uuid,text)','EXECUTE')
     or has_function_privilege('authenticated','public.artales_open_economic_correction(uuid,uuid,text)','EXECUTE')
     or not has_function_privilege('service_role','public.artales_open_economic_correction(uuid,uuid,text)','EXECUTE') then
    raise exception 'Unexpected C2 schema/RPC permissions';
  end if;
end;
$$;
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
-- C2c isolated candidate, not a production migration. Requires C2b.
-- All grant and review entry points remain server-only SECURITY INVOKER.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,public.reader_entitlement_requests in share row exclusive mode;

alter table public.reader_entitlement_requests add column economic_review_result jsonb;
-- No synthetic review evidence for legacy terminal requests.
create function public.artales_guard_entitlement_request()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if tg_op='INSERT' then
    if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
      raise exception 'Entitlement request requires canonical RPC' using errcode='23514';
    end if;
    if new.status<>'pending' or new.economic_review_result is not null
      or new.reviewed_by_user_id is not null or new.reviewed_at is not null or new.admin_note is not null then
      raise exception 'New entitlement request must be pending' using errcode='23514';
    end if;
    return new;
  end if;
  if row(new.id,new.requested_by_user_id,new.target_user_id,new.work_id,new.request_type,new.note,new.created_at)
    is distinct from row(old.id,old.requested_by_user_id,old.target_user_id,old.work_id,old.request_type,old.note,old.created_at) then
    raise exception 'Entitlement request facts are immutable' using errcode='23514';
  end if;
  if old.status<>'pending' then
    -- Allow the existing reviewed-by FK ON DELETE SET NULL, but never reopen
    -- a terminal review or change its result/notes/decision time.
    if row(new.status,new.economic_review_result,new.reviewed_at,new.admin_note)
      is distinct from row(old.status,old.economic_review_result,old.reviewed_at,old.admin_note)
      or (new.reviewed_by_user_id is distinct from old.reviewed_by_user_id and new.reviewed_by_user_id is not null) then
      raise exception 'Entitlement review is terminal' using errcode='23514';
    end if;
    return new;
  end if;
  if new.status='pending' then
    if new.economic_review_result is not null or new.reviewed_by_user_id is not null or new.reviewed_at is not null or new.admin_note is not null then
      raise exception 'Pending request cannot contain review evidence' using errcode='23514';
    end if;
  elsif new.status in ('approved','rejected') then
    if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
      raise exception 'Entitlement review requires canonical RPC' using errcode='23514';
    end if;
    if new.reviewed_by_user_id is null or new.reviewed_at is null
      or not exists(select 1 from public.profiles where id=new.reviewed_by_user_id and is_active and role::text='admin')
      or not coalesce(new.economic_review_result @> jsonb_build_object('ok',true,'code',new.status,'request_id',new.id),false) then
      raise exception 'Entitlement review requires matching decision evidence' using errcode='23514';
    end if;
    if new.status='approved' then
      if new.economic_review_result->>'grant_outcome' not in ('granted','already_granted')
        or new.economic_review_result->>'grant_outcome' is null
        or not exists(select 1 from public.reader_entitlements e where e.id=(new.economic_review_result->>'entitlement_id')::uuid
          and e.user_id=new.target_user_id and e.work_id=new.work_id and e.entitlement_type='online_read'
          and e.is_active and e.starts_at<=new.reviewed_at and (e.expires_at is null or e.expires_at>new.reviewed_at)) then
        raise exception 'Approved review lacks matching direct access' using errcode='23514';
      end if;
    elsif new.economic_review_result ? 'entitlement_id' then
      raise exception 'Rejected review cannot claim a grant' using errcode='23514';
    end if;
  else
    raise exception 'Unsupported entitlement request transition' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_entitlement_request() from public,anon,authenticated,service_role;
create trigger artales_entitlement_request_guard before insert or update on public.reader_entitlement_requests
for each row execute function public.artales_guard_entitlement_request();

-- Protect existing grants from accidental reclassification and require the
-- reciprocal debit evidence for every NEW paid grant. Ordinary deactivation
-- and FK cleanup remain separate from this integrity check. Do not repair
-- historical rows or assume old paid grants have proven provenance.
create function public.artales_guard_current_entitlement()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  f jsonb:=new.metadata->'economic_funding_v1';
  debit public.reader_credit_ledger%rowtype;
  member_debit public.reader_member_unlock_ledger%rowtype;
  v_new_grant boolean:=true;
begin
  if tg_op='UPDATE' then
    if row(new.id,new.user_id,new.work_id,new.entitlement_type)
       is distinct from row(old.id,old.user_id,old.work_id,old.entitlement_type) then
      raise exception 'Entitlement identity is immutable' using errcode='23514';
    end if;
    v_new_grant:=row(new.source,new.starts_at,new.expires_at,new.metadata->'economic_funding_v1',new.is_active)
      is distinct from row(old.source,old.starts_at,old.expires_at,old.metadata->'economic_funding_v1',old.is_active);
    if old.is_active and (old.expires_at is null or old.expires_at>clock_timestamp()) and new.is_active and v_new_grant then
      raise exception 'Existing active entitlement must be preserved' using errcode='23514';
    end if;
  end if;
  -- Old application used grant-then-review in separate requests. Fence new
  -- manual grants before deploying the new UI so stale writers cannot leave
  -- a partially approved request. Keep existing FK SET NULL cleanup possible.
  if new.is_active and new.source='manual_grant' and new.entitlement_type='online_read' then
    if v_new_grant then
      if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
        raise exception 'Manual grant requires canonical RPC' using errcode='23514';
      end if;
    elsif tg_op='UPDATE' and (new.note is distinct from old.note
      or (new.granted_by_user_id is distinct from old.granted_by_user_id and new.granted_by_user_id is not null)) then
      if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
        raise exception 'Manual grant requires canonical RPC' using errcode='23514';
      end if;
    end if;
  end if;
  if not new.is_active or not v_new_grant then return new; end if;
  if new.source not in ('credit_spend','subscription_monthly') then
    if f is not null then raise exception 'Nonpaid grant cannot retain paid funding marker' using errcode='23514'; end if;
    return new;
  end if;
  if f is null or jsonb_typeof(f) is distinct from 'object' then
    raise exception 'New paid grant requires funding identity' using errcode='23514';
  end if;
  if f->>'ledger'='at' then
    select * into debit from public.reader_credit_ledger where id=(f->>'debit_id')::uuid;
    if not found or debit.user_id<>new.user_id or debit.credit_type<>'at_credit' or debit.source<>'credit_spend'
       or debit.amount>=0 or debit.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from new.id::text
       or (new.entitlement_type='membership_access' and
           (new.source<>'subscription_monthly' or debit.metadata->>'kind' is distinct from 'membership_activation'))
       or (new.entitlement_type='online_read' and
           (new.source<>'credit_spend' or debit.metadata->>'kind' is distinct from 'online_unlock_spend'
            or debit.metadata->>'work_id' is distinct from new.work_id::text))
       or new.entitlement_type not in ('membership_access','online_read') then
      raise exception 'New paid grant lacks matching AT debit' using errcode='23514';
    end if;
    if new.entitlement_type='membership_access' then
      if new.starts_at is distinct from (debit.metadata->>'starts_at')::timestamptz
        or new.expires_at is distinct from (debit.metadata->>'expires_at')::timestamptz
        or new.metadata->>'plan' is distinct from debit.metadata->>'plan' then
        raise exception 'New membership funding terms mismatch' using errcode='23514';
      end if;
    elsif new.starts_at is distinct from (debit.metadata->'economic_benefit_v1'->>'granted_at')::timestamptz
       or new.expires_at is not null then
      raise exception 'New AT unlock funding terms mismatch' using errcode='23514';
    end if;
  elsif f->>'ledger'='member' then
    select * into member_debit from public.reader_member_unlock_ledger where id=(f->>'debit_id')::uuid;
    if not found or member_debit.user_id<>new.user_id or member_debit.amount<>-1
      or member_debit.source<>'online_unlock_spend' or new.source<>'subscription_monthly'
      or new.entitlement_type<>'online_read'
      or member_debit.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from new.id::text
      or member_debit.metadata->>'work_id' is distinct from new.work_id::text
      or new.starts_at is distinct from (member_debit.metadata->'economic_benefit_v1'->>'granted_at')::timestamptz
      or new.expires_at is not null then
      raise exception 'New paid grant lacks matching member debit' using errcode='23514';
    end if;
  else
    raise exception 'Unsupported grant funding ledger' using errcode='23514';
  end if;
  -- Reactivation against a historical paid debit is not an authorized refund
  -- or grant operation. C2b allocates a fresh debit for every new paid grant.
  if tg_op='UPDATE' and not old.is_active and f is not distinct from old.metadata->'economic_funding_v1' then
    raise exception 'Historical paid grant cannot be reactivated by replaying funding' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_current_entitlement() from public,anon,authenticated,service_role;
create trigger artales_current_entitlement_guard before insert or update on public.reader_entitlements
for each row execute function public.artales_guard_current_entitlement();

-- The existing per-profile serialization boundary. Preserve an existing
-- currently usable direct grant verbatim (a no-op is not a new independent
-- grant). A future scheduled grant is a conflict, not a reason to take payment.
-- An expired direct grant stays as history; a fresh permanent manual grant
-- gets a fresh ID. Manual grants can still target any existing work, as before.
create function public.artales_grant_manual_online_read(p_actor_id uuid,p_user_id uuid,p_work_id uuid,p_note text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c2_entitlement_rpc_scope'
as $$
declare
  e public.reader_entitlements%rowtype;
  v_now timestamptz;
  v_id uuid;
begin
  if p_actor_id is null or p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok',false,'code','invalid_grant_target');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Entitlement grant requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id in (p_actor_id,p_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if not exists(select 1 from public.profiles where id=p_user_id and is_active) then
    return jsonb_build_object('ok',false,'code','invalid_account');
  end if;
  perform 1 from public.works where id=p_work_id for share;
  if not found then return jsonb_build_object('ok',false,'code','invalid_grant_target'); end if;
  v_now:=clock_timestamp();
  select * into e from public.reader_entitlements where user_id=p_user_id and work_id=p_work_id
    and entitlement_type='online_read' and is_active for update;
  if found then
    if e.expires_at is null or e.expires_at>v_now then
      if e.starts_at>v_now then return jsonb_build_object('ok',false,'code','scheduled_grant_conflict'); end if;
      return jsonb_build_object('ok',true,'code','already_granted','entitlement_id',e.id);
    end if;
    update public.reader_entitlements set is_active=false,updated_at=v_now where id=e.id;
  end if;
  insert into public.reader_entitlements(user_id,work_id,entitlement_type,source,granted_by_user_id,note,starts_at)
    values(p_user_id,p_work_id,'online_read','manual_grant',p_actor_id,p_note,v_now)
    returning id into v_id;
  return jsonb_build_object('ok',true,'code','granted','entitlement_id',v_id);
end;
$$;

create function public.artales_request_online_read_grant(p_actor_id uuid,p_user_id uuid,p_work_id uuid,p_note text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c2_entitlement_rpc_scope'
as $$
declare v_id uuid;
begin
  if p_actor_id is null or p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok',false,'code','invalid_grant_target');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Entitlement request requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id in (p_actor_id,p_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text in ('admin','editor')) then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if not exists(select 1 from public.profiles where id=p_user_id and is_active) then
    return jsonb_build_object('ok',false,'code','invalid_account');
  end if;
  perform 1 from public.works where id=p_work_id for share;
  if not found then return jsonb_build_object('ok',false,'code','invalid_grant_target'); end if;
  select id into v_id from public.reader_entitlement_requests where requested_by_user_id=p_actor_id
    and target_user_id=p_user_id and work_id=p_work_id and status='pending'
    and request_type='online_read_manual_grant' and note is not distinct from p_note
    order by created_at,id limit 1;
  if found then return jsonb_build_object('ok',true,'code','request_exists','request_id',v_id); end if;
  insert into public.reader_entitlement_requests(requested_by_user_id,target_user_id,work_id,request_type,status,note)
    values(p_actor_id,p_user_id,p_work_id,'online_read_manual_grant','pending',p_note) returning id into v_id;
  return jsonb_build_object('ok',true,'code','request_created','request_id',v_id);
end;
$$;

create function public.artales_review_entitlement_request(p_actor_id uuid,p_request_id uuid,p_decision text,p_admin_note text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c2_entitlement_rpc_scope'
as $$
declare
  v_user_id uuid;
  v_work_id uuid;
  q public.reader_entitlement_requests%rowtype;
  g jsonb;
  v_result jsonb;
  v_now timestamptz;
begin
  if p_actor_id is null or p_request_id is null or p_decision is null or p_decision not in ('approved','rejected') then
    return jsonb_build_object('ok',false,'code','invalid_review');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Entitlement review requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select target_user_id,work_id into v_user_id,v_work_id from public.reader_entitlement_requests where id=p_request_id;
  if not found then return jsonb_build_object('ok',false,'code','request_not_found'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into q from public.reader_entitlement_requests where id=p_request_id for update;
  if not found or q.target_user_id is distinct from v_user_id or q.work_id is distinct from v_work_id
      or q.request_type<>'online_read_manual_grant' then
    return jsonb_build_object('ok',false,'code','request_changed');
  end if;
  if q.status<>'pending' then
    if q.status=p_decision and q.reviewed_by_user_id=p_actor_id and q.admin_note is not distinct from p_admin_note
      and q.economic_review_result is not null then
      return q.economic_review_result;
    end if;
    return jsonb_build_object('ok',false,'code','request_already_reviewed','status',q.status);
  end if;
  v_result:=jsonb_build_object('ok',true,'code',p_decision,'request_id',q.id);
  if p_decision='approved' then
    g:=public.artales_grant_manual_online_read(p_actor_id,v_user_id,v_work_id,coalesce(p_admin_note,'Approved editor recommendation.'));
    if g->>'ok' is distinct from 'true' then return g; end if;
    v_result:=v_result||jsonb_build_object('grant_outcome',g->>'code','entitlement_id',g->>'entitlement_id');
  end if;
  v_now:=clock_timestamp();
  update public.reader_entitlement_requests set status=p_decision,reviewed_by_user_id=p_actor_id,
    reviewed_at=v_now,admin_note=p_admin_note,updated_at=v_now,economic_review_result=v_result where id=q.id;
  return v_result;
end;
$$;

-- Single consistent snapshot, full SQL aggregates rather than PostgREST row
-- pages. The support figure is the existing display metric, not cash/AT
-- issuance or legal accounts. Preserve the existing valid EUR base/fallback.
create function public.artales_read_wallet_totals(p_user_id uuid)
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
    'at_credit_balance',a.balance::text,'member_unlock_balance',m.balance::text,
    'gifted_at',a.gifted::text,'patronage_total_at',floor(a.gifted+s.minor/100)::text,
    'membership',(select jsonb_build_object('starts_at',e.starts_at,'expires_at',e.expires_at,'metadata',e.metadata)
       from public.reader_entitlements e where e.user_id=p_user_id and e.entitlement_type='membership_access'
       and e.is_active and e.starts_at<=statement_timestamp() and (e.expires_at is null or e.expires_at>statement_timestamp())
       order by e.expires_at desc nulls last,e.id limit 1))
    from account cross join at_totals a cross join member_totals m cross join support s),
    jsonb_build_object('ok',false,'code','invalid_account'))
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

  -- A scheduled legitimate direct grant is not replaced or charged again.
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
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
  order by is_active desc,created_at desc,id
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

create or replace function public.artales_claim_welcome_unlock(p_user_id uuid,p_work_id uuid)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_claimed timestamptz;
  v_now timestamptz;
  v_entitlement_id uuid;
begin
  if p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok',false,'code','invalid_unlock_target');
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  select welcome_unlock_claimed_at into v_claimed from public.profiles
    where id=p_user_id and is_active and role::text='reader' for update;
  if not found then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
  v_now := clock_timestamp();
  perform 1 from public.works where id=p_work_id and status::text='published' for share;
  if not found then return jsonb_build_object('ok',false,'code','invalid_unlock_target'); end if;
  select id into v_entitlement_id from public.reader_entitlements
    where user_id=p_user_id and work_id=p_work_id and entitlement_type='online_read'
      and is_active and starts_at<=v_now and (expires_at is null or expires_at>v_now)
    limit 1;
  if found then
    return jsonb_build_object('ok',true,'code','already_unlocked','entitlement_id',v_entitlement_id);
  end if;
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and entitlement_type='membership_access' and is_active and starts_at<=v_now
    and (expires_at is null or expires_at>v_now) and metadata->>'plan'='library') then
    return jsonb_build_object('ok',true,'code','already_unlocked');
  end if;
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
  end if;
  if v_claimed is not null then
    return jsonb_build_object('ok',false,'code','welcome_already_used');
  end if;
  select id into v_entitlement_id from public.reader_entitlements
    where user_id=p_user_id and work_id=p_work_id and entitlement_type='online_read'
    order by is_active desc,created_at desc limit 1;
  if found then
    update public.reader_entitlements
      set source='welcome_unlock',granted_by_user_id=null,note='Free Reader welcome unlock.',
        is_active=true,starts_at=v_now,expires_at=null,updated_at=v_now,
        metadata=metadata-'economic_funding_v1'-'kind'-'unlocked_at'-'price_at'
      where id=v_entitlement_id;
  else
    insert into public.reader_entitlements(user_id,work_id,entitlement_type,source,note,starts_at)
      values(p_user_id,p_work_id,'online_read','welcome_unlock','Free Reader welcome unlock.',v_now)
      returning id into v_entitlement_id;
  end if;
  -- Trigger owns the durable claim marker. It is part of this transaction.
  return jsonb_build_object('ok',true,'code','welcome_claimed','entitlement_id',v_entitlement_id);
end;
$$;

revoke insert,update,delete,truncate on public.reader_entitlements,public.reader_entitlement_requests from public,anon,authenticated;
revoke delete,truncate on public.reader_entitlement_requests from service_role;
revoke truncate on public.reader_entitlements from service_role;
do $$
declare f regprocedure;
begin
  foreach f in array array[
    'public.artales_grant_manual_online_read(uuid,uuid,uuid,text)'::regprocedure,
    'public.artales_request_online_read_grant(uuid,uuid,uuid,text)'::regprocedure,
    'public.artales_review_entitlement_request(uuid,uuid,text,text)'::regprocedure,
    'public.artales_read_wallet_totals(uuid)'::regprocedure
  ] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
      or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected C2c RPC ACL: %',f; end if;
  end loop;
  if has_table_privilege('anon','public.reader_entitlements','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.reader_entitlements','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','public.reader_entitlement_requests','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.reader_entitlement_requests','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.reader_entitlement_requests','DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.reader_entitlements','TRUNCATE') then
    raise exception 'Unexpected C2c entitlement/request ACL';
  end if;
end;
$$;
END;
$artales_c2_atomic$;
