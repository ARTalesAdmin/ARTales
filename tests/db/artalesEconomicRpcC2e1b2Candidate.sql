-- C2e.1b.2: consented substitution from traceable other AT.
-- Isolated candidate only. No live payment, entitlement mutation or migration.
lock table public.profiles in exclusive mode;
lock table public.reader_credit_ledger,public.artales_economic_correction_resolutions,
  artales_economic_private.reconciliation_offers,artales_economic_private.reconciliation_choices in share row exclusive mode;
create table artales_economic_private.reconciliation_credit_followups (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null unique references public.artales_economic_correction_cases(id),
  offer_id uuid not null unique references artales_economic_private.reconciliation_offers(id),
  user_id uuid not null,
  actor_id uuid not null,
  review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
  debit_id uuid not null unique,
  settled_at_credit bigint not null check(settled_at_credit between 1 and 2147483647),
  held_before bigint not null check(held_before>=0),
  reversed_before bigint not null check(reversed_before>=0),
  created_at timestamptz not null default clock_timestamp()
);
alter table artales_economic_private.reconciliation_credit_followups enable row level security;
revoke all on artales_economic_private.reconciliation_credit_followups from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.reconciliation_credit_followups to service_role;

-- Source eligibility is deliberately narrower than the normal wallet total.
-- No unknown legacy opening, original/other corrected purchase, arbitrary
-- admin credit, or purchase without matching verified order evidence.
create function artales_economic_private.alternative_at_sources(p_user_id uuid)
returns table(emission_id uuid,allocation_order bigint,remaining bigint)
language sql stable security invoker set search_path=pg_catalog
as $$
 select b.emission_id,b.allocation_order,artales_economic_private.emission_remaining(b.emission_id,b.user_id)
 from artales_economic_private.at_emissions b join public.reader_credit_ledger e on e.id=b.emission_id and e.user_id=b.user_id
 where b.user_id=p_user_id and e.credit_type='at_credit' and e.amount>0
   and not exists(select 1 from public.artales_economic_correction_cases c where c.emission_id=b.emission_id)
   and not artales_economic_private.at_emission_is_held(b.emission_id,b.user_id)
   and (e.source in ('promo','bonus') or (e.source='purchase' and exists(
     select 1 from public.orders o where o.user_id=b.user_id and o.id::text=e.metadata->>'order_id'
       and o.status='fulfilled' and o.payment_status='paid' and nullif(o.provider_payment_id,'') is not null
       and not (o.metadata?'economic_correction_case_id')
       and o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id,'emission_id',e.id,'issued_at_credit',e.amount)
       and o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,'provider',o.provider,'amount_minor',o.total_amount_cents,
         'currency',o.currency,'verification_method','admin_attestation'))))
   and artales_economic_private.emission_remaining(b.emission_id,b.user_id)>0
$$;
create function artales_economic_private.alternative_at_available(p_user_id uuid)
returns bigint language sql stable security invoker set search_path=pg_catalog
as $$ select coalesce(sum(s.remaining),0)::bigint from artales_economic_private.alternative_at_sources(p_user_id) s $$;
-- This first substitution path covers actual funded books/membership only.
-- Contributions and recursively substituted purchases are manual review.
create function artales_economic_private.alternative_at_supported(s jsonb)
returns boolean language sql immutable security invoker set search_path=pg_catalog
as $$
 select coalesce((s->>'consumed_at')::bigint between 1 and 2147483647
   and jsonb_typeof(s->'allocations')='array'
   and not exists(select 1 from jsonb_array_elements(s->'allocations') a
     where a->>'kind' is null or a->>'kind' not in ('online_unlock_spend','membership_activation')
       or a->>'entitlement_id' is null or a->>'source' is distinct from 'credit_spend')
   and (select coalesce(sum((a->>'allocated_at')::bigint),0) from jsonb_array_elements(s->'allocations') a)=(s->>'consumed_at')::bigint,false)
$$;
revoke execute on function artales_economic_private.alternative_at_sources(uuid),artales_economic_private.alternative_at_available(uuid),
  artales_economic_private.alternative_at_supported(jsonb) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.alternative_at_sources(uuid),artales_economic_private.alternative_at_available(uuid),
  artales_economic_private.alternative_at_supported(jsonb) to service_role;

create or replace function artales_economic_private.care_case_economically_closed(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
  select exists(
    select 1 from public.artales_economic_correction_cases c
    join public.orders o on o.id=c.order_id
    where c.id=p_case_id and o.metadata->>'economic_correction_case_id'=c.id::text
      and (exists(select 1 from artales_economic_private.reconciliation_credit_followups f
        join public.reader_credit_ledger d on d.id=f.debit_id and d.user_id=f.user_id
        where f.case_id=c.id and f.user_id=o.user_id and d.credit_type='at_credit' and d.source='admin_adjustment'
          and d.amount::bigint=-f.settled_at_credit and d.metadata->>'kind'='reconciliation_at_spend'
          and d.metadata->>'credit_followup_id'=f.id::text
          and artales_economic_private.emission_remaining(c.emission_id,f.user_id)=0
          and (select sum(a.quantity) from artales_economic_private.at_allocations a where a.debit_id=d.id)=f.settled_at_credit)
        or (c.outcome='internal_corrected' and exists(
        select 1 from public.reader_credit_ledger d where d.id=c.reversal_id and d.user_id=o.user_id
          and d.credit_type='at_credit' and d.source='admin_adjustment' and d.amount::bigint=-c.reversed_at_credit::bigint
          and d.metadata->>'correction_case_id'=c.id::text and d.metadata->>'reversed_emission_id'=c.emission_id::text))
        or exists(select 1 from public.artales_economic_correction_resolutions r where r.case_id=c.id
          and (r.decision in ('dismissed_after_review','replacement_verified')
            or (r.decision='remaining_reversed' and (r.unsettled_at_credit=0 or exists(
              select 1 from artales_economic_private.reconciliation_payment_followups f
              where f.case_id=c.id and f.original_resolution_id=r.id and f.settled_at_credit=r.unsettled_at_credit))))))
  )
$$;

create or replace function artales_economic_private.reconciliation_choice_check(p_user_id uuid,p_offer_id uuid,p_choice text)
returns text language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype;
begin
  if p_choice is null or p_choice not in ('alternative_at','replacement_payment','unwind_review') then return 'invalid_choice'; end if;
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Choice requires READ COMMITTED' using errcode='25000'; end if;
  perform 1 from public.profiles where id=p_user_id and is_active for update;
  if not found then return 'offer_unavailable'; end if;
  select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and user_id=p_user_id;
  if not found then return 'offer_unavailable'; end if;
  if exists(select 1 from artales_economic_private.reconciliation_offers where case_id=f.case_id and version>f.version)
    or artales_economic_private.reconciliation_snapshot(f.case_id,f.actor_id,p_user_id) is distinct from f.snapshot then return 'stale_offer'; end if;
  if p_choice='alternative_at' then
    if not artales_economic_private.alternative_at_supported(f.snapshot) then return 'manual_funding_review'; end if;
    if artales_economic_private.alternative_at_available(p_user_id)<(f.snapshot->>'consumed_at')::bigint then return 'insufficient_available_at'; end if;
  elsif p_choice='replacement_payment' and (f.snapshot->>'replacement_minor' is null or (f.snapshot->>'replacement_minor')::bigint<=0) then
    return 'manual_amount_review';
  end if;
  return 'eligible';
end;
$$;

create or replace function public.artales_guard_correction_resolution()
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
    raise exception 'Case not eligible for resolution' using errcode='23514';
  end if;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if not found or v_user_id is null then raise exception 'Correction order missing' using errcode='23514'; end if;
  perform 1 from public.profiles where id in (new.actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin') then
    raise exception 'Invalid correction reviewer' using errcode='23514';
  end if;
  if exists(select 1 from artales_economic_private.reconciliation_credit_followups f where f.case_id=c.id
    and not (new.decision='remaining_reversed' and f.held_before>0 and f.actor_id=new.actor_id
      and f.review_ref=new.review_reference and f.held_before=new.reversed_at_credit and f.settled_at_credit=new.unsettled_at_credit)) then
    raise exception 'Correction already has alternative credit settlement' using errcode='23514';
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
  if v_expected is null or v_expected<0 or v_expected>e.amount
    or not artales_economic_private.at_emission_is_held(e.id,v_user_id) then
    raise exception 'Disputed emission requires reconciliation' using errcode='23514';
  end if;
  if new.decision='dismissed_after_review' then
    if new.held_at_released is distinct from v_expected then
      raise exception 'Invalid dismissed hold quantity' using errcode='23514';
    end if;
  elsif new.decision='replacement_verified' then
    if c.reason<>'payment_failure' or o.provider<>'manual_qr'
      or new.replacement_amount_minor is distinct from o.total_amount_cents
      or new.replacement_currency is distinct from o.currency
      or new.replacement_payment_id is not distinct from o.provider_payment_id
      or new.held_at_released is distinct from v_expected then
      raise exception 'Replacement payment terms mismatch' using errcode='23514';
    end if;
  elsif new.decision='remaining_reversed' then
    if v_expected<=0 or new.reversed_at_credit is distinct from v_expected
      or new.unsettled_at_credit is distinct from e.amount::bigint-v_expected
      or new.held_at_released<>0 then
      raise exception 'Remaining reversal quantity mismatch' using errcode='23514';
    end if;
  else
    raise exception 'Unsupported correction decision' using errcode='23514';
  end if;
  return new;
end;
$$;

create or replace function public.artales_guard_customer_credit_debit()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_balance numeric;
begin
  if new.metadata->>'kind'='reconciliation_at_spend' then
    if current_setting('transaction_isolation')<>'read committed' then raise exception 'Alternative credit debit requires READ COMMITTED' using errcode='25000'; end if;
    perform 1 from public.profiles where id=new.user_id and is_active for update;
    if not found or new.credit_type<>'at_credit' or new.source<>'admin_adjustment' or new.amount>=0
      or not exists(select 1 from artales_economic_private.reconciliation_credit_followups f
        where f.id::text=new.metadata->>'credit_followup_id' and f.debit_id=new.id and f.user_id=new.user_id
          and f.case_id::text=new.metadata->>'correction_case_id' and f.offer_id::text=new.metadata->>'offer_id'
          and f.settled_at_credit=-(new.amount::bigint))
      or artales_economic_private.alternative_at_available(new.user_id)<-(new.amount::bigint)
      then raise exception 'Alternative credit debit requires exact settlement evidence' using errcode='23514'; end if;
    return new;
  end if;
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
      ) and not exists(
        select 1 from public.artales_economic_correction_resolutions r
        join public.artales_economic_correction_cases c on c.id=r.case_id
        join public.reader_credit_ledger e on e.id=c.emission_id
        where c.id::text=new.metadata->>'correction_case_id'
          and c.outcome='review_required' and r.decision='remaining_reversed'
          and r.reversal_id=new.id and c.order_id::text=new.metadata->>'order_id'
          and c.emission_id::text=new.metadata->>'reversed_emission_id'
          and r.id::text=new.metadata->>'correction_resolution_id'
          and e.user_id=new.user_id and e.credit_type='at_credit' and e.source='purchase'
          and e.metadata->>'order_id'=c.order_id::text
          and r.reversed_at_credit=-(new.amount::bigint)
          and e.amount::bigint=r.reversed_at_credit+r.unsettled_at_credit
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
  if new.metadata->>'kind'='reconciliation_at_spend' then
    -- Unlike ordinary FIFO, never spend unknown opening value or any source
    -- associated with a correction case, even if it is currently spendable.
    for b in select * from artales_economic_private.alternative_at_sources(new.user_id) order by allocation_order loop
      exit when need=0;
      take:=least(need,b.remaining);
      insert into artales_economic_private.at_allocations(debit_id,user_id,emission_id,quantity)
        values(new.id,new.user_id,b.emission_id,take);
      need:=need-take;
    end loop;
    if need<>0 then raise exception 'Alternative credit allocation incomplete' using errcode='23514'; end if;
    return new;
  end if;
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

-- Validate both the current accepted offer and the exact still-available
-- sources under the account lock. No arbitrary admin debit or re-consent.
create function artales_economic_private.validate_credit_followup(p_actor_id uuid,p_case_id uuid,p_offer_id uuid)
returns text language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; code text;
begin
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Credit follow-up requires READ COMMITTED' using errcode='25000'; end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
  select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
  if not found then return 'offer_unavailable'; end if;
  perform 1 from public.profiles where id in (p_actor_id,f.user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
  code:=artales_economic_private.reconciliation_choice_check(f.user_id,f.id,'alternative_at');
  if code<>'eligible' then return code; end if;
  if not exists(select 1 from artales_economic_private.reconciliation_choices c
    where c.offer_id=f.id and c.user_id=f.user_id and c.choice='alternative_at' and c.accepted_snapshot=f.snapshot) then return 'consent_required'; end if;
  return 'eligible';
end;
$$;
revoke execute on function artales_economic_private.validate_credit_followup(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.validate_credit_followup(uuid,uuid,uuid) to service_role;
create function artales_economic_private.guard_credit_followup()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare code text;
begin
  code:=artales_economic_private.validate_credit_followup(new.actor_id,new.case_id,new.offer_id);
  if code<>'eligible' or not exists(select 1 from artales_economic_private.reconciliation_offers f
    where f.id=new.offer_id and f.case_id=new.case_id and f.user_id=new.user_id
      and new.settled_at_credit=(f.snapshot->>'consumed_at')::bigint
      and new.held_before=(f.snapshot->>'held_at')::bigint
      and new.reversed_before=(f.snapshot->>'reversed_at')::bigint) then
    raise exception 'Credit follow-up rejected: %',code using errcode='23514';
  end if;
  new.created_at:=clock_timestamp();
  return new;
end;
$$;
revoke execute on function artales_economic_private.guard_credit_followup() from public,anon,authenticated,service_role;
create trigger artales_guard_credit_followup before insert on artales_economic_private.reconciliation_credit_followups
for each row execute function artales_economic_private.guard_credit_followup();

-- Direct valid event insertion and RPC use exactly the same atomic effects.
-- The old reversal is never applied twice; the original entitlement and
-- original allocations are not changed. No orphan followup can commit.
create function artales_economic_private.apply_credit_followup()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v jsonb; e uuid; r public.artales_economic_correction_resolutions%rowtype;
begin
  if new.held_before>0 then
    v:=public.artales_settle_economic_correction(new.case_id,new.actor_id,'remaining_reversed',new.review_ref,null,null,null);
    if v->>'code' is distinct from 'remaining_reversed' or (v->>'reversed_at_credit')::bigint is distinct from new.held_before
      or (v->>'unsettled_at_credit')::bigint is distinct from new.settled_at_credit then
      raise exception 'Alternative credit remainder reversal unconfirmed' using errcode='23514'; end if;
  end if;
  select emission_id into strict e from public.artales_economic_correction_cases where id=new.case_id;
  if artales_economic_private.emission_remaining(e,new.user_id) is distinct from 0::bigint then
    raise exception 'Original AT remainder not removed' using errcode='23514'; end if;
  if new.held_before+new.reversed_before>0 then
    select * into r from public.artales_economic_correction_resolutions where case_id=new.case_id;
    if not found or r.decision<>'remaining_reversed' or r.reversed_at_credit<>new.held_before+new.reversed_before
      or r.unsettled_at_credit<>new.settled_at_credit then raise exception 'Original reversal evidence mismatch' using errcode='23514'; end if;
  end if;
  insert into public.reader_credit_ledger(id,user_id,credit_type,amount,source,note,metadata)
    values(new.debit_id,new.user_id,'at_credit',-new.settled_at_credit::integer,'admin_adjustment','Customer-approved alternative AT settlement',
      jsonb_build_object('kind','reconciliation_at_spend','credit_followup_id',new.id,'correction_case_id',new.case_id,'offer_id',new.offer_id));
  if (select coalesce(sum(a.quantity),0) from artales_economic_private.at_allocations a where a.debit_id=new.debit_id)<>new.settled_at_credit
    or exists(select 1 from artales_economic_private.at_allocations a where a.debit_id=new.debit_id
      and (a.user_id<>new.user_id or a.emission_id is null or a.emission_id=e)) then
    raise exception 'Alternative credit allocation evidence mismatch' using errcode='23514'; end if;
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
    values(new.user_id,'care:credit:'||new.id,'transaction',1,'Platba vyřešena','Payment resolved',
      'Podle vaší volby jsme použili '||new.settled_at_credit||' AT z vašeho účtu. Vaše nákupy jsme nezrušili.',
      'As requested, we used '||new.settled_at_credit||' AT from your account. We have not cancelled your purchases.','reconciliation');
  return new;
end;
$$;
revoke execute on function artales_economic_private.apply_credit_followup() from public,anon,authenticated,service_role;
create trigger artales_apply_credit_followup after insert on artales_economic_private.reconciliation_credit_followups
for each row execute function artales_economic_private.apply_credit_followup();

create function public.artales_confirm_reconciliation_credit(p_actor_id uuid,p_case_id uuid,p_offer_id uuid,p_review_ref text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; q artales_economic_private.reconciliation_credit_followups%rowtype; code text;
begin
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Credit follow-up requires READ COMMITTED' using errcode='25000'; end if;
  if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','offer_unavailable'); end if;
  perform 1 from public.profiles where id in (p_actor_id,f.user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into q from artales_economic_private.reconciliation_credit_followups where case_id=p_case_id;
  if found then
    if q.offer_id is distinct from p_offer_id or q.actor_id is distinct from p_actor_id or q.review_ref is distinct from p_review_ref then
      return jsonb_build_object('ok',false,'code','followup_conflict'); end if;
  else
    code:=artales_economic_private.validate_credit_followup(p_actor_id,p_case_id,p_offer_id);
    if code<>'eligible' then return jsonb_build_object('ok',false,'code',code); end if;
    insert into artales_economic_private.reconciliation_credit_followups(case_id,offer_id,user_id,actor_id,review_ref,debit_id,settled_at_credit,held_before,reversed_before)
      values(f.case_id,f.id,f.user_id,p_actor_id,p_review_ref,gen_random_uuid(),(f.snapshot->>'consumed_at')::bigint,
        (f.snapshot->>'held_at')::bigint,(f.snapshot->>'reversed_at')::bigint) returning * into q;
  end if;
  if not artales_economic_private.care_case_economically_closed(q.case_id) then raise exception 'Credit settlement incomplete' using errcode='23514'; end if;
  return jsonb_build_object('ok',true,'code','credit_confirmed','case_id',q.case_id,'offer_id',q.offer_id,'followup_id',q.id,
    'debit_id',q.debit_id,'settled_at_credit',q.settled_at_credit,'removed_at',q.held_before,'external_refund','not_performed');
end;
$$;

-- Exact immutable lineage from substitute source to the original purchase
-- debit: pair intervals of each source allocation and original debit's
-- disputed share. Do not map the whole original purchase to every source.
-- Source ordering is the stored allocation order; claim ordering is UUID.
create function artales_economic_private.credit_funding_edges(p_followup_id uuid)
returns table(source_emission_id uuid,original_debit_id uuid,entitlement_id uuid,allowance_id uuid,quantity bigint)
language sql stable security invoker set search_path=pg_catalog
as $$
 with q as (select f.debit_id,f.user_id,o.snapshot from artales_economic_private.reconciliation_credit_followups f
   join artales_economic_private.reconciliation_offers o on o.id=f.offer_id where f.id=p_followup_id),
 src as (select a.emission_id,a.quantity,
   sum(a.quantity) over(order by b.allocation_order) as hi
   from q join artales_economic_private.at_allocations a on a.debit_id=q.debit_id and a.user_id=q.user_id
   join artales_economic_private.at_emissions b on b.emission_id=a.emission_id and b.user_id=a.user_id),
 dst as (select (x->>'debit_id')::uuid as debit_id,(x->>'entitlement_id')::uuid as entitlement_id,
   (x->>'allowance_id')::uuid as allowance_id,(x->>'allocated_at')::bigint as quantity,
   sum((x->>'allocated_at')::bigint) over(order by x->>'debit_id') as hi
   from q cross join lateral jsonb_array_elements(q.snapshot->'allocations') x)
 select s.emission_id,d.debit_id,d.entitlement_id,d.allowance_id,
   (least(s.hi,d.hi)-greatest(s.hi-s.quantity,d.hi-d.quantity))::bigint
 from src s cross join dst d where least(s.hi,d.hi)>greatest(s.hi-s.quantity,d.hi-d.quantity)
$$;
revoke execute on function artales_economic_private.credit_funding_edges(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.credit_funding_edges(uuid) to service_role;

-- New correction of a substitute purchase must expose its exact downstream
-- links, not pretend the administrative debit has no funded benefits.
-- Automated recursive settlement/unwind is deliberately not in this slice.
create function public.artales_read_reconciliation_dependencies(p_actor_id uuid,p_case_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select case when exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')
   and exists(select 1 from public.artales_economic_correction_cases where id=p_case_id)
 then jsonb_build_object('ok',true,'case_id',p_case_id,'links',coalesce((
   select jsonb_agg(jsonb_build_object('settlement_case_id',f.case_id,'original_debit_id',x.original_debit_id,
     'entitlement_id',x.entitlement_id,'allowance_id',x.allowance_id,'quantity',x.quantity) order by f.case_id,x.original_debit_id)
   from public.artales_economic_correction_cases c
   join artales_economic_private.at_allocations a on a.emission_id=c.emission_id
   join artales_economic_private.reconciliation_credit_followups f on f.debit_id=a.debit_id and f.user_id=a.user_id
   cross join lateral artales_economic_private.credit_funding_edges(f.id) x
   where c.id=p_case_id and x.source_emission_id=c.emission_id),'[]'::jsonb))
 else jsonb_build_object('ok',false,'code','case_unavailable') end
$$;

create or replace function artales_economic_private.reconciliation_offer_display(p_offer_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',f.id,'case_id',f.case_id,'version',f.version,'created_at',f.created_at,
   'issued_at',(f.snapshot->>'issued_at')::bigint,'held_at',(f.snapshot->>'held_at')::bigint,
   'reversed_at',(f.snapshot->>'reversed_at')::bigint,'consumed_at',(f.snapshot->>'consumed_at')::bigint,
   'replacement_minor',(f.snapshot->>'replacement_minor')::bigint,'currency',f.snapshot->>'currency',
   'books',(f.snapshot->>'books')::bigint,'memberships',(f.snapshot->>'memberships')::bigint,'member_books',(f.snapshot->>'member_books')::bigint,
   'choice',ch.choice,'recorded_at',ch.created_at,
   'alternative_available_at',artales_economic_private.alternative_at_available(f.user_id)::text,
   'alternative_supported',artales_economic_private.alternative_at_supported(f.snapshot),
   'credit_followup',case when q.id is not null then jsonb_build_object('id',q.id,'settled_at_credit',q.settled_at_credit,
      'removed_at',q.held_before,'recorded_at',q.created_at) end,
   'payment_followup',case when p.id is not null then jsonb_build_object('id',p.id,'amount_minor',p.amount_minor,
     'currency',p.currency,'settled_at_credit',p.settled_at_credit,'recorded_at',p.created_at) end,
   'status',case when artales_economic_private.care_case_economically_closed(f.case_id) then 'closed'
     when artales_economic_private.reconciliation_snapshot(f.case_id,f.actor_id,f.user_id) is distinct from f.snapshot then 'stale'
     when ch.offer_id is not null then 'recorded' else 'awaiting_choice' end)
 from artales_economic_private.reconciliation_offers f left join artales_economic_private.reconciliation_choices ch on ch.offer_id=f.id
 left join artales_economic_private.reconciliation_payment_followups p on p.offer_id=f.id
 left join artales_economic_private.reconciliation_credit_followups q on q.offer_id=f.id where f.id=p_offer_id
$$;

create or replace function public.artales_read_economic_correction(p_case_id uuid,p_actor_id uuid)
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
    'replacement_amount_minor',r.replacement_amount_minor,'replacement_currency',r.replacement_currency,
    'reversal_id',r.reversal_id,'reversed_at_credit',r.reversed_at_credit,'unsettled_at_credit',r.unsettled_at_credit,
    'can_replace',coalesce(not artales_economic_private.care_case_economically_closed(c.id) and c.outcome='review_required' and c.reason='payment_failure' and r.id is null
      and remaining is not null and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.provider='manual_qr' and o.status='fulfilled' and o.payment_status='paid',false),
    'can_reverse',coalesce(not artales_economic_private.care_case_economically_closed(c.id) and c.outcome='review_required' and c.reason in ('fraud','payment_failure','admin_error')
      and r.id is null and remaining>0 and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.status='fulfilled' and o.payment_status='paid',false),
    'can_dismiss',coalesce(not artales_economic_private.care_case_economically_closed(c.id) and c.outcome='review_required' and c.reason<>'customer_withdrawal' and r.id is null
      and remaining is not null and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.status='fulfilled' and o.payment_status='paid',false));
end;
$$;

do $$
declare f regprocedure;
begin
  foreach f in array array['public.artales_confirm_reconciliation_credit(uuid,uuid,uuid,text)'::regprocedure,
    'public.artales_read_reconciliation_dependencies(uuid,uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute') or not has_function_privilege('service_role',f,'execute')
      then raise exception 'Unexpected alternative AT RPC grant'; end if;
  end loop;
  if has_table_privilege('anon','artales_economic_private.reconciliation_credit_followups','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','artales_economic_private.reconciliation_credit_followups','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','artales_economic_private.reconciliation_credit_followups','UPDATE,DELETE,TRUNCATE')
    or has_function_privilege('service_role','artales_economic_private.apply_credit_followup()','execute') then raise exception 'Unexpected alternative AT grants'; end if;
end;
$$;
