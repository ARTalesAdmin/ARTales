-- C2e.3c.1 isolated candidate: cancel mixed-source membership and return
-- independently funded AT to their ORIGINAL source. Not a new emission.
lock table public.profiles in exclusive mode;
lock table public.reader_credit_ledger,public.reader_entitlements,
 artales_economic_private.at_allocations,artales_economic_private.reconciliation_membership_unwinds in share row exclusive mode;
create table artales_economic_private.at_allocation_returns (
 debit_id uuid not null,
 emission_id uuid not null,
 user_id uuid not null,
 quantity bigint not null check(quantity between 1 and 2147483647),
 unwind_id uuid not null references artales_economic_private.reconciliation_membership_unwinds(id),
 credit_id uuid not null unique references public.reader_credit_ledger(id),
 created_at timestamptz not null default clock_timestamp(),
 primary key(debit_id,emission_id),
 foreign key(debit_id,emission_id) references artales_economic_private.at_allocations(debit_id,emission_id),
 foreign key(emission_id,user_id) references artales_economic_private.at_emissions(emission_id,user_id)
);
create index artales_at_return_source_idx on artales_economic_private.at_allocation_returns(emission_id,user_id);
create index artales_at_return_unwind_idx on artales_economic_private.at_allocation_returns(unwind_id);
alter table artales_economic_private.at_allocation_returns enable row level security;
revoke all on artales_economic_private.at_allocation_returns from public,anon,authenticated,service_role;
grant select on artales_economic_private.at_allocation_returns to service_role;

-- Source must be demonstrably independent and still uncorrected; no legacy
-- pool, arbitrary admin grant, recursively substituted funding, or unknown
-- payment. A fully spent but proven source is eligible for a return.
create function artales_economic_private.return_source_eligible(p_user_id uuid,p_emission_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.at_emissions b join public.reader_credit_ledger e on e.id=b.emission_id and e.user_id=b.user_id
   where b.user_id=p_user_id and b.emission_id=p_emission_id and e.credit_type='at_credit' and e.amount>0
   and not exists(select 1 from public.artales_economic_correction_cases c where c.emission_id=b.emission_id)
   and not artales_economic_private.at_emission_is_held(b.emission_id,b.user_id)
   and (e.source in ('promo','bonus') or (e.source='purchase' and exists(
     select 1 from public.orders o where o.user_id=b.user_id and o.id::text=e.metadata->>'order_id'
       and o.status='fulfilled' and o.payment_status='paid' and nullif(o.provider_payment_id,'') is not null
       and not (o.metadata?'economic_correction_case_id')
       and o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id,'emission_id',e.id,'issued_at_credit',e.amount)
       and o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,'provider',o.provider,'amount_minor',o.total_amount_cents,
         'currency',o.currency,'verification_method','admin_attestation')))))
$$;
-- An accepted plan identifies each exact original allocation, not an
-- untraceable aggregate. Return the complete independent share or none.
create function artales_economic_private.mixed_membership_return_plan(p_user_id uuid,s jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare x jsonb; a record; total bigint; disputed bigint; result jsonb:='[]';
begin
 if s is null or jsonb_typeof(s->'allocations') is distinct from 'array' then return null; end if;
 for x in select value from jsonb_array_elements(s->'allocations') order by value->>'debit_id' loop
   if (x->>'allocated_at')::bigint=(x->>'debit_at')::bigint then continue; end if;
   if x->>'kind' is distinct from 'membership_activation' or x->>'source' is distinct from 'credit_spend'
     or coalesce((x->>'allocated_at')::bigint,0)<=0 or (x->>'allocated_at')::bigint>=(x->>'debit_at')::bigint then return null; end if;
   total:=0;disputed:=0;
   for a in select aa.* from artales_economic_private.at_allocations aa
     where aa.debit_id::text=x->>'debit_id' and aa.user_id=p_user_id order by aa.emission_id
   loop
     if a.emission_id is null or exists(select 1 from artales_economic_private.at_allocation_returns rt where rt.debit_id=a.debit_id and rt.emission_id=a.emission_id) then return null; end if;
     total:=total+a.quantity;
     if a.emission_id::text=s->>'emission_id' then disputed:=disputed+a.quantity;continue; end if;
     if not artales_economic_private.return_source_eligible(p_user_id,a.emission_id) then return null; end if;
     result:=result||jsonb_build_array(jsonb_build_object('debit_id',a.debit_id,'emission_id',a.emission_id,'quantity',a.quantity));
   end loop;
   if total is distinct from (x->>'debit_at')::bigint or disputed is distinct from (x->>'allocated_at')::bigint then return null; end if;
 end loop;
 return result;
end;
$$;
create function artales_economic_private.membership_return_total(p_plan jsonb)
returns bigint language sql immutable security invoker set search_path=pg_catalog
as $$
 select case when jsonb_typeof(p_plan)='array' then
   (select coalesce(sum((x->>'quantity')::bigint),0)::bigint from jsonb_array_elements(p_plan) x) end
$$;
revoke execute on function artales_economic_private.return_source_eligible(uuid,uuid),
 artales_economic_private.mixed_membership_return_plan(uuid,jsonb),artales_economic_private.membership_return_total(jsonb)
 from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.return_source_eligible(uuid,uuid),
 artales_economic_private.mixed_membership_return_plan(uuid,jsonb),artales_economic_private.membership_return_total(jsonb) to service_role;

-- Both the service insert guard and non-callable allocation trigger check
-- the immutable, reviewed event and exact remaining one-time return.
create function artales_economic_private.valid_membership_at_return(p_credit_id uuid,p_user_id uuid,p_type text,p_amount integer,p_source text,p_metadata jsonb)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select coalesce(p_credit_id is not null and p_type='at_credit' and p_source='admin_adjustment' and p_amount>0
   and exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu
     cross join lateral jsonb_array_elements(coalesce(mu.manifest->'returns','[]'::jsonb)) x
     join artales_economic_private.at_allocations aa on aa.debit_id::text=x->>'debit_id' and aa.emission_id::text=x->>'emission_id'
     join public.artales_economic_correction_cases c on c.id=mu.case_id
     where mu.id::text=p_metadata->>'membership_unwind_id' and mu.user_id=p_user_id and aa.user_id=p_user_id
       and aa.emission_id<>c.emission_id and aa.quantity=p_amount and (x->>'quantity')::bigint=p_amount
       and x->>'debit_id'=p_metadata->>'original_debit_id' and x->>'emission_id'=p_metadata->>'original_emission_id'
       and artales_economic_private.return_source_eligible(p_user_id,aa.emission_id)
       and not exists(select 1 from artales_economic_private.at_allocation_returns rt where rt.debit_id=aa.debit_id and rt.emission_id=aa.emission_id)),false)
$$;
revoke execute on function artales_economic_private.valid_membership_at_return(uuid,uuid,text,integer,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.valid_membership_at_return(uuid,uuid,text,integer,text,jsonb) to service_role;

create or replace function artales_economic_private.emission_remaining(p_emission_id uuid,p_user_id uuid)
returns bigint language sql security invoker set search_path=pg_catalog
as $$
  select (e.amount::numeric-coalesce((select sum(a.quantity)
      from artales_economic_private.at_allocations a where a.emission_id=b.emission_id),0)
      +coalesce((select sum(rt.quantity) from artales_economic_private.at_allocation_returns rt
        where rt.emission_id=b.emission_id and rt.user_id=b.user_id),0))::bigint
    from artales_economic_private.at_emissions b
    join public.reader_credit_ledger e on e.id=b.emission_id and e.user_id=b.user_id
    where b.emission_id=p_emission_id and b.user_id=p_user_id
      and e.credit_type='at_credit' and e.amount>0
$$;

create or replace function public.artales_guard_customer_credit_debit()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_balance numeric;
begin
  if new.metadata->>'kind'='membership_cancel_at_return' then
    if current_setting('transaction_isolation')<>'read committed' then raise exception 'AT return requires READ COMMITTED' using errcode='25000'; end if;
    perform 1 from public.profiles where id=new.user_id and is_active for update;
    if not found or not artales_economic_private.valid_membership_at_return(new.id,new.user_id,new.credit_type,new.amount,new.source,new.metadata)
      then raise exception 'AT return requires exact cancellation evidence' using errcode='23514'; end if;
    return new;
  end if;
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
  if new.metadata->>'kind'='membership_cancel_at_return' then
    if not artales_economic_private.valid_membership_at_return(new.id,new.user_id,new.credit_type,new.amount,new.source,new.metadata) then
      raise exception 'AT return requires exact cancellation evidence' using errcode='23514'; end if;
    insert into artales_economic_private.at_allocation_returns(debit_id,emission_id,user_id,quantity,unwind_id,credit_id)
      values((new.metadata->>'original_debit_id')::uuid,(new.metadata->>'original_emission_id')::uuid,new.user_id,new.amount,
        (new.metadata->>'membership_unwind_id')::uuid,new.id);
    return new;
  end if;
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
  v_returns jsonb:='[]';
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
          where ma.emission_id::text=d.metadata->'economic_benefit_v1'->>'allowance_id' and ma.user_id=e.user_id
            and m.source='online_unlock_spend')
        ) order by d.created_at,d.id),'[]'::jsonb)
        into v_allocations
        from artales_economic_private.at_allocations a join public.reader_credit_ledger d on d.id=a.debit_id
        where a.emission_id=e.id and a.user_id=e.user_id
          and not exists(select 1 from artales_economic_private.at_allocation_returns rt where rt.debit_id=a.debit_id and rt.emission_id=a.emission_id);
      select coalesce(jsonb_agg(jsonb_build_object('debit_id',rt.debit_id,'credit_id',rt.credit_id,'quantity',rt.quantity,
        'cancellation_case_id',mu.case_id) order by rt.debit_id),'[]'::jsonb) into v_returns
      from artales_economic_private.at_allocation_returns rt
      join artales_economic_private.reconciliation_membership_unwinds mu on mu.id=rt.unwind_id
      where rt.emission_id=e.id and rt.user_id=e.user_id;
    end if;
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=c.id;
  return jsonb_build_object('ok',true,'case_id',c.id,'order_id',c.order_id,'reason',c.reason,'original_outcome',c.outcome,
    'provenance',provenance,'emission_id',c.emission_id,'issued_at',e.amount,'remaining_at',remaining,'held_at',held,
    'allocations',v_allocations,'returned_allocations',v_returns,'resolution_id',r.id,'resolution',r.decision,'review_reference',r.review_reference,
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

create or replace function artales_economic_private.reconciliation_snapshot(p_case_id uuid,p_actor_id uuid,p_user_id uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare d jsonb; o public.orders%rowtype; i bigint; h bigint; r bigint; used_at bigint; minor numeric;
  a jsonb; result jsonb; allocated bigint; books bigint; memberships bigint; member_books bigint;
begin
  if artales_economic_private.care_case_economically_closed(p_case_id) then return null; end if;
  d:=public.artales_read_economic_correction(p_case_id,p_actor_id);
  if d->>'ok' is distinct from 'true' or d->>'reason' is distinct from 'payment_failure'
    or d->>'provenance' is distinct from 'allocated' or d->>'original_outcome' is distinct from 'review_required'
    or (d->>'resolution' is not null and d->>'resolution'<>'remaining_reversed') then return null; end if;
  select * into o from public.orders where id=(d->>'order_id')::uuid and user_id=p_user_id;
  if not found or o.provider<>'manual_qr' or o.status<>'fulfilled' or o.payment_status<>'paid'
    or o.currency not in ('EUR','CZK') or o.total_amount_cents<=0
    or o.metadata->>'checkout_kind' is distinct from 'credit_topup'
    or not coalesce(o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,'provider',o.provider,
      'amount_minor',o.total_amount_cents,'currency',o.currency,'verification_method','admin_attestation'),false)
    or not coalesce(o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id,
      'emission_id',(d->>'emission_id')::uuid,'issued_at_credit',(d->>'issued_at')::bigint),false) then return null; end if;
  i:=(d->>'issued_at')::bigint; h:=(d->>'held_at')::bigint; r:=coalesce((d->>'reversed_at_credit')::bigint,0);
  if i<=0 or h<0 or r<0 or h+r>i then return null; end if;
  if d->>'resolution' is null then
    if h is distinct from (d->>'remaining_at')::bigint
      or not artales_economic_private.at_emission_is_held((d->>'emission_id')::uuid,p_user_id) then return null; end if;
  elsif h<>0 or (d->>'remaining_at')::bigint<>0 then return null; end if;
  used_at:=i-h-r;
  if d->>'resolution'='remaining_reversed' and (used_at<=0 or used_at is distinct from (d->>'unsettled_at_credit')::bigint) then return null; end if;
  select coalesce(jsonb_agg(x order by x->>'debit_id'),'[]'::jsonb),coalesce(sum((x->>'allocated_at')::bigint),0),
    count(*) filter(where x->>'kind'='online_unlock_spend'),count(*) filter(where x->>'kind'='membership_activation'),
    coalesce(sum(jsonb_array_length(x->'member_claims')),0)
    into a,allocated,books,memberships,member_books
    from jsonb_array_elements(d->'allocations') x where x->>'source'<>'admin_adjustment';
  if allocated<>used_at then return null; end if;
  minor:=o.total_amount_cents::numeric*(i-r);
  result:=jsonb_build_object('issued_at',i,'held_at',h,'reversed_at',r,'consumed_at',used_at,
    'replacement_minor',case when mod(minor,i)=0 then (minor/i)::bigint end,'currency',o.currency,
    'books',books,'memberships',memberships,'member_books',member_books,
    'emission_id',d->>'emission_id','resolution_id',d->>'resolution_id','allocations',a,
    'original_minor',o.total_amount_cents);
  -- Only mixed funding changes versioned terms. Previously accepted pure
  -- offers remain byte-for-byte identical. Unknown sources stay review-only.
  if exists(select 1 from jsonb_array_elements(a) x where (x->>'allocated_at')::bigint<(x->>'debit_at')::bigint) then
    result:=result||jsonb_build_object('mixed_restore',artales_economic_private.mixed_membership_return_plan(p_user_id,result));
  end if;
  return result;
end;
$$;

create or replace function artales_economic_private.membership_unwind_manifest(p_case_id uuid,p_user_id uuid,s jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare x jsonb; mc jsonb; d public.reader_credit_ledger%rowtype;
 e public.reader_entitlements%rowtype; a public.reader_member_unlock_ledger%rowtype;
 m public.reader_member_unlock_ledger%rowtype; child public.reader_entitlements%rowtype;
 mem jsonb:='[]'; books jsonb:='[]'; allowances jsonb:='[]'; one_book jsonb;
 used bigint; remaining bigint; expected bigint; total_at bigint:=0; direct_count bigint:=0; child_count bigint:=0;
 return_plan jsonb;
begin
 if s is null or coalesce((s->>'memberships')::bigint,0)<=0 or jsonb_typeof(s->'allocations') is distinct from 'array' then return null; end if;
 return_plan:=artales_economic_private.mixed_membership_return_plan(p_user_id,s);
 if return_plan is null or (jsonb_array_length(return_plan)>0 and s->'mixed_restore' is distinct from return_plan)
   then return null; end if;
 for x in select value from jsonb_array_elements(s->'allocations') loop
   if x->>'source' is distinct from 'credit_spend' or coalesce((x->>'allocated_at')::bigint,0)<=0
     or (x->>'allocated_at')::bigint>(x->>'debit_at')::bigint
     or (x->>'kind' is distinct from 'membership_activation' and (x->>'allocated_at')::bigint is distinct from (x->>'debit_at')::bigint)
     then return null; end if;
   total_at:=total_at+(x->>'allocated_at')::bigint;
   if x->>'kind'='online_unlock_spend' then
     one_book:=artales_economic_private.book_unwind_grants(p_user_id,s||jsonb_build_object('allocations',jsonb_build_array(x),'consumed_at',1,'memberships',0,'member_books',0));
     if one_book is null then return null; end if;
     books:=books||one_book;direct_count:=direct_count+1;continue;
   end if;
   if x->>'kind' is distinct from 'membership_activation' then return null; end if;
   select * into d from public.reader_credit_ledger where id::text=x->>'debit_id' and user_id=p_user_id;
   if not found or d.source<>'credit_spend' or d.credit_type<>'at_credit' or d.amount>=0
     or d.metadata->>'kind' is distinct from 'membership_activation' or -d.amount::bigint is distinct from (x->>'debit_at')::bigint
     or (select coalesce(sum(aa.quantity),0) from artales_economic_private.at_allocations aa
          where aa.debit_id=d.id and aa.user_id=p_user_id and aa.emission_id::text=s->>'emission_id')<>(x->>'allocated_at')::bigint
     or (select coalesce(sum(aa.quantity),0) from artales_economic_private.at_allocations aa where aa.debit_id=d.id and aa.user_id=p_user_id)<>-d.amount::bigint
     then return null; end if;
   select * into e from public.reader_entitlements where id::text=x->>'entitlement_id' and user_id=p_user_id;
   if not found or e.entitlement_type<>'membership_access' or e.source<>'subscription_monthly' or not e.is_active or e.work_id is not null
     or e.metadata->'economic_funding_v1' is distinct from jsonb_build_object('ledger','at','debit_id',d.id)
     or d.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from e.id::text
     or e.metadata->>'plan' is distinct from d.metadata->>'plan'
     or e.metadata->>'price_at' is distinct from (-d.amount::bigint)::text
     or e.starts_at is distinct from (d.metadata->>'starts_at')::timestamptz
     or e.expires_at is distinct from (d.metadata->>'expires_at')::timestamptz or e.expires_at is null or e.expires_at<=e.starts_at
     or artales_economic_private.membership_is_cancelled(e.id,p_user_id)
     or exists(select 1 from artales_economic_private.membership_pauses pp
       left join artales_economic_private.membership_resumptions rr on rr.pause_id=pp.id
       where pp.entitlement_id=e.id and (pp.case_id<>p_case_id or rr.pause_id is not null))
     then return null; end if;
   mem:=mem||jsonb_build_array(to_jsonb(e));
   expected:=(d.metadata->'economic_request'->>'member_unlocks')::bigint;
   if expected is null or expected<0 or jsonb_typeof(x->'member_claims') is distinct from 'array' then return null; end if;
   if expected=0 then
     if x->>'allowance_id' is not null or d.metadata->'economic_benefit_v1'->>'allowance_id' is not null
       or jsonb_array_length(x->'member_claims')<>0 then return null; end if;
     continue;
   end if;
   select * into a from public.reader_member_unlock_ledger where id::text=x->>'allowance_id' and user_id=p_user_id;
   if not found or a.source<>'membership_activation' or a.amount<>expected or a.metadata->>'kind' is distinct from 'membership_unlock_allowance'
     or d.metadata->'economic_benefit_v1'->>'allowance_id' is distinct from a.id::text
     or a.metadata->'economic_funding_v1' is distinct from jsonb_build_object('ledger','at','debit_id',d.id)
     or a.metadata->>'plan' is distinct from d.metadata->>'plan'
     or a.metadata->>'starts_at' is distinct from d.metadata->>'starts_at' or a.metadata->>'expires_at' is distinct from d.metadata->>'expires_at'
     then return null; end if;
   remaining:=artales_economic_private.member_emission_remaining(a.id,p_user_id);
   if remaining is null or remaining<0 or remaining>expected then return null; end if;
   used:=0;
   for mc in select value from jsonb_array_elements(x->'member_claims') loop
     select * into m from public.reader_member_unlock_ledger where id::text=mc->>'debit_id' and user_id=p_user_id;
     if not found or m.source<>'online_unlock_spend' or m.amount<>-1 or m.metadata->>'kind' is distinct from 'member_online_unlock_spend'
       or mc->>'quantity' is distinct from '1' or not exists(select 1 from artales_economic_private.member_allocations ma
         where ma.debit_id=m.id and ma.user_id=p_user_id and ma.emission_id=a.id and ma.quantity=1)
       or (select coalesce(sum(ma.quantity),0) from artales_economic_private.member_allocations ma where ma.debit_id=m.id and ma.user_id=p_user_id)<>1 then return null; end if;
     select * into child from public.reader_entitlements where id::text=mc->>'entitlement_id' and user_id=p_user_id;
     if not found or not child.is_active or child.entitlement_type<>'online_read' or child.source<>'subscription_monthly'
       or child.expires_at is not null or child.work_id::text is distinct from m.metadata->>'work_id'
       or child.starts_at is distinct from (m.metadata->'economic_benefit_v1'->>'granted_at')::timestamptz
       or m.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from child.id::text
       or child.metadata->'economic_funding_v1' is distinct from jsonb_build_object('ledger','member','debit_id',m.id)
       then return null; end if;
     books:=books||jsonb_build_array(to_jsonb(child));used:=used+1;child_count:=child_count+1;
   end loop;
   if used+remaining<>expected or used<>(select count(*) from artales_economic_private.member_allocations ma where ma.emission_id=a.id and ma.user_id=p_user_id) then return null; end if;
   allowances:=allowances||jsonb_build_array(jsonb_build_object('id',a.id,'remaining',remaining,'original',to_jsonb(a)));
 end loop;
 if total_at is distinct from (s->>'consumed_at')::bigint or jsonb_array_length(mem)<>(s->>'memberships')::bigint
   or direct_count<>(s->>'books')::bigint or child_count<>(s->>'member_books')::bigint
   or (select count(distinct g->>'id') from jsonb_array_elements(mem||books) g)<>jsonb_array_length(mem||books)
   or (select count(distinct g->>'id') from jsonb_array_elements(allowances) g)<>jsonb_array_length(allowances) then return null; end if;
 return jsonb_build_object('memberships',mem,'books',books,'allowances',allowances,'returns',return_plan);
end;
$$;

create or replace function artales_economic_private.membership_unwind_effects_complete(p_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu where mu.id=p_id
   and not exists(select 1 from jsonb_array_elements(coalesce(mu.manifest->'returns','[]'::jsonb)) x
     where not exists(select 1 from artales_economic_private.at_allocation_returns rt
       join public.reader_credit_ledger l on l.id=rt.credit_id and l.user_id=rt.user_id
       where rt.unwind_id=mu.id and rt.user_id=mu.user_id and rt.debit_id::text=x->>'debit_id'
         and rt.emission_id::text=x->>'emission_id' and rt.quantity=(x->>'quantity')::bigint
         and l.credit_type='at_credit' and l.source='admin_adjustment' and l.amount=rt.quantity
         and l.metadata->>'kind'='membership_cancel_at_return'))
   and not exists(select 1 from jsonb_array_elements(mu.manifest->'books') g
     join public.reader_entitlements e on e.id=(g->>'id')::uuid
     where e.is_active and e.metadata->'economic_funding_v1'=g->'metadata'->'economic_funding_v1')
   and not exists(select 1 from jsonb_array_elements(mu.manifest->'allowances') a
     where artales_economic_private.member_emission_remaining((a->>'id')::uuid,mu.user_id) is distinct from 0::bigint
       or ((a->>'remaining')::bigint>0 and not exists(
         select 1 from public.reader_member_unlock_ledger d join artales_economic_private.member_allocations ma on ma.debit_id=d.id
         where d.user_id=mu.user_id and d.source='admin_adjustment' and d.amount::bigint=-(a->>'remaining')::bigint
           and d.metadata->>'kind'='membership_cancel_allowance' and d.metadata->>'membership_unwind_id'=mu.id::text
           and d.metadata->>'allowance_id'=a->>'id' and ma.user_id=mu.user_id and ma.emission_id::text=a->>'id'
           and ma.quantity=(a->>'remaining')::bigint))))
$$;

create or replace function artales_economic_private.apply_membership_unwind()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v jsonb; e uuid; n bigint; a jsonb; q bigint; returned bigint:=0;
begin
 if new.held_before>0 then
   v:=public.artales_settle_economic_correction(new.case_id,new.actor_id,'remaining_reversed',new.review_ref,null,null,null);
   if v->>'code' is distinct from 'remaining_reversed' or (v->>'reversed_at_credit')::bigint is distinct from new.held_before
     or (v->>'unsettled_at_credit')::bigint is distinct from new.settled_at_credit
     then raise exception 'Membership cancellation remainder unconfirmed' using errcode='23514'; end if;
 end if;
 select emission_id into strict e from public.artales_economic_correction_cases where id=new.case_id;
 if artales_economic_private.emission_remaining(e,new.user_id) is distinct from 0::bigint then
   raise exception 'Original AT remainder not removed' using errcode='23514'; end if;
 for a in select value from jsonb_array_elements(new.manifest->'allowances') loop
   q:=(a->>'remaining')::bigint;
   if q>0 then
     insert into public.reader_member_unlock_ledger(user_id,amount,source,note,metadata)
       values(new.user_id,-q::integer,'admin_adjustment','Unused member unlocks cancelled',
         jsonb_build_object('kind','membership_cancel_allowance','membership_unwind_id',new.id,'allowance_id',a->>'id'));
   end if;
 end loop;
 update public.reader_entitlements et set is_active=false,updated_at=clock_timestamp()
 from jsonb_array_elements(new.manifest->'books') g
 where et.id=(g->>'id')::uuid and et.user_id=new.user_id and et.is_active and to_jsonb(et)=g;
 get diagnostics n=row_count;
 if n<>jsonb_array_length(new.manifest->'books') then raise exception 'Membership cancellation grant mismatch' using errcode='23514'; end if;
 for a in select value from jsonb_array_elements(coalesce(new.manifest->'returns','[]'::jsonb)) loop
   q:=(a->>'quantity')::bigint;
   insert into public.reader_credit_ledger(user_id,credit_type,amount,source,note,metadata)
     values(new.user_id,'at_credit',q::integer,'admin_adjustment','AT returned after membership cancellation',
       jsonb_build_object('kind','membership_cancel_at_return','membership_unwind_id',new.id,
         'original_debit_id',a->>'debit_id','original_emission_id',a->>'emission_id'));
   returned:=returned+q;
 end loop;
 if not artales_economic_private.membership_unwind_effects_complete(new.id)
   then raise exception 'Membership cancellation effects incomplete' using errcode='23514'; end if;
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
 values(new.user_id,'care:membership-cancel:'||new.id,'transaction',1,'Členství a nákupy zrušeny','Membership and purchases cancelled',
   'Podle vaší volby jsme zrušili členství a související nákupy z této platby, včetně nevyužitých odemčení. Ostatní nákupy jsme nezměnili.'||case when returned>0 then ' Na účet jsme vám vrátili '||returned||' AT z ostatních zdrojů.' else '' end,
   'As requested, we cancelled the membership and related purchases from this payment, including unused member unlocks. Your other purchases are unchanged.'||case when returned>0 then ' We returned '||returned||' AT from other credits to your account.' else '' end,'reconciliation');
 return new;
end;
$$;

create or replace function public.artales_confirm_membership_unwind(p_actor_id uuid,p_case_id uuid,p_offer_id uuid,p_review_ref text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; mu artales_economic_private.reconciliation_membership_unwinds%rowtype; code text;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Membership cancellation requires READ COMMITTED' using errcode='25000'; end if;
 if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
 if not found then return jsonb_build_object('ok',false,'code','offer_unavailable'); end if;
 perform 1 from public.profiles where id in(p_actor_id,f.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into mu from artales_economic_private.reconciliation_membership_unwinds where case_id=p_case_id;
 if found then
   if mu.offer_id is distinct from p_offer_id or mu.actor_id is distinct from p_actor_id or mu.review_ref is distinct from p_review_ref then
     return jsonb_build_object('ok',false,'code','unwind_conflict'); end if;
 else
   code:=artales_economic_private.validate_membership_unwind(p_actor_id,p_case_id,p_offer_id);
   if code<>'eligible' then return jsonb_build_object('ok',false,'code',code); end if;
   insert into artales_economic_private.reconciliation_membership_unwinds(case_id,offer_id,actor_id,review_ref)
     values(p_case_id,p_offer_id,p_actor_id,p_review_ref) returning * into mu;
 end if;
 if not artales_economic_private.care_case_economically_closed(mu.case_id) then raise exception 'Membership cancellation incomplete' using errcode='23514'; end if;
 return jsonb_build_object('ok',true,'code','membership_cancelled','case_id',mu.case_id,'offer_id',mu.offer_id,'unwind_id',mu.id,
   'membership_count',jsonb_array_length(mu.manifest->'memberships'),'book_count',jsonb_array_length(mu.manifest->'books'),
   'removed_unlocks',(select coalesce(sum((a->>'remaining')::bigint),0) from jsonb_array_elements(mu.manifest->'allowances') a),
   'returned_at',artales_economic_private.membership_return_total(coalesce(mu.manifest->'returns','[]'::jsonb)),
   'removed_at',mu.held_before,'external_refund','not_performed');
end;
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
   'membership_pending',artales_economic_private.membership_case_pending(f.case_id),
   'membership_return_at',case when f.snapshot?'mixed_restore' then artales_economic_private.membership_return_total(f.snapshot->'mixed_restore') else 0 end,
   'membership_unwind_eligible',artales_economic_private.membership_unwind_manifest(f.case_id,f.user_id,f.snapshot) is not null,
   'membership_unwind',case when mu.id is not null then jsonb_build_object('id',mu.id,
      'membership_count',jsonb_array_length(mu.manifest->'memberships'),'book_count',jsonb_array_length(mu.manifest->'books'),
      'removed_unlocks',(select coalesce(sum((x->>'remaining')::bigint),0) from jsonb_array_elements(mu.manifest->'allowances') x),
      'returned_at',artales_economic_private.membership_return_total(coalesce(mu.manifest->'returns','[]'::jsonb)),
      'removed_at',mu.held_before,'recorded_at',mu.created_at) end,
   'book_unwind_eligible',artales_economic_private.book_unwind_grants(f.user_id,f.snapshot) is not null,
   'book_unwind',case when bu.id is not null then jsonb_build_object('id',bu.id,'book_count',bu.book_count,
     'removed_at',bu.held_before,'recorded_at',bu.created_at) end,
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
 left join artales_economic_private.reconciliation_credit_followups q on q.offer_id=f.id
 left join artales_economic_private.reconciliation_book_unwinds bu on bu.offer_id=f.id
 left join artales_economic_private.reconciliation_membership_unwinds mu on mu.offer_id=f.id where f.id=p_offer_id
$$;

do $$
begin
 if has_table_privilege('authenticated','artales_economic_private.at_allocation_returns','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('anon','artales_economic_private.at_allocation_returns','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('service_role','artales_economic_private.at_allocation_returns','INSERT,UPDATE,DELETE,TRUNCATE')
  or not has_table_privilege('service_role','artales_economic_private.at_allocation_returns','SELECT')
  or has_function_privilege('authenticated','artales_economic_private.valid_membership_at_return(uuid,uuid,text,integer,text,jsonb)','execute')
  or has_function_privilege('service_role','artales_economic_private.allocate_at_entry()','execute')
 then raise exception 'Unexpected AT return ACL'; end if;
end;
$$;
