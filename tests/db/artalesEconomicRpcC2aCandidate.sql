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
