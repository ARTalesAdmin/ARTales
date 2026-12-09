-- C2e.3d: reviewed acceptance of supplied elapsed membership value.
-- Isolated candidate only; no legal/production activation, no refund or debt.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,public.reader_credit_ledger,public.reader_member_unlock_ledger,
 public.artales_economic_correction_resolutions in share row exclusive mode;
create table artales_economic_private.elapsed_membership_losses (
 id uuid primary key default gen_random_uuid(),
 case_id uuid not null unique references public.artales_economic_correction_cases(id),
 user_id uuid not null,
 actor_id uuid not null,
 review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
 review_attested boolean not null check(review_attested),
 review_digest text not null check(review_digest ~ '^[0-9a-f]{64}$'),
 accepted_at bigint not null check(accepted_at>0),
 removed_at bigint not null check(removed_at>=0),
 previously_reversed_at bigint not null check(previously_reversed_at>=0),
 snapshot jsonb not null check(jsonb_typeof(snapshot)='object'),
 manifest jsonb not null check(jsonb_typeof(manifest)='object'),
 created_at timestamptz not null default clock_timestamp()
);
alter table artales_economic_private.elapsed_membership_losses enable row level security;
revoke all on artales_economic_private.elapsed_membership_losses from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.elapsed_membership_losses to service_role;

-- Any proven original membership ending no later than case opening is
-- excluded from ordinary customer collection/cancellation. Changed,
-- previously paused or mixed cases still need a separate manual decision.
create function artales_economic_private.elapsed_membership_review_required(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from public.artales_economic_correction_cases c
   join public.orders o on o.id=c.order_id
   join artales_economic_private.at_allocations a on a.emission_id=c.emission_id and a.user_id=o.user_id
   join public.reader_credit_ledger d on d.id=a.debit_id and d.user_id=o.user_id
   where c.id=p_case_id and c.reason='payment_failure' and d.source='credit_spend'
     and d.metadata->>'kind'='membership_activation'
     and (d.metadata->>'expires_at')::timestamptz<=c.created_at
     and not exists(select 1 from artales_economic_private.at_allocation_returns rt
       where rt.debit_id=a.debit_id and rt.emission_id=a.emission_id))
$$;
revoke execute on function artales_economic_private.elapsed_membership_review_required(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.elapsed_membership_review_required(uuid) to service_role;

create or replace function artales_economic_private.care_case_economically_closed(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
  select exists(
    select 1 from public.artales_economic_correction_cases c
    join public.orders o on o.id=c.order_id
    where c.id=p_case_id and o.metadata->>'economic_correction_case_id'=c.id::text
      and (exists(select 1 from artales_economic_private.elapsed_membership_losses l
        where l.case_id=c.id and l.user_id=o.user_id
          and artales_economic_private.emission_remaining(c.emission_id,o.user_id)=0
          and (l.removed_at+l.previously_reversed_at=0 or exists(
            select 1 from public.artales_economic_correction_resolutions r
            join public.reader_credit_ledger d on d.id=r.reversal_id and d.user_id=l.user_id
            where r.case_id=c.id and r.decision='remaining_reversed'
              and r.reversed_at_credit=l.removed_at+l.previously_reversed_at
              and r.unsettled_at_credit=l.accepted_at and d.amount::bigint=-r.reversed_at_credit
              and d.credit_type='at_credit' and d.source='admin_adjustment'
              and d.metadata->>'correction_resolution_id'=r.id::text
              and d.metadata->>'reversed_emission_id'=c.emission_id::text)))
        or exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu
        where mu.case_id=c.id and mu.user_id=o.user_id
          and artales_economic_private.emission_remaining(c.emission_id,o.user_id)=0
          and artales_economic_private.membership_unwind_effects_complete(mu.id))
        or exists(select 1 from artales_economic_private.reconciliation_book_unwinds bu
        where bu.case_id=c.id and bu.user_id=o.user_id
          and artales_economic_private.emission_remaining(c.emission_id,o.user_id)=0
          and not exists(select 1 from jsonb_array_elements(bu.grants) g
            join public.reader_entitlements e on e.id=(g->>'id')::uuid
            where e.is_active and e.metadata->'economic_funding_v1'=g->'metadata'->'economic_funding_v1'))
        or exists(select 1 from artales_economic_private.reconciliation_credit_followups f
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
  if exists(select 1 from artales_economic_private.reconciliation_book_unwinds bu where bu.case_id=c.id
    and not (new.decision='remaining_reversed' and bu.held_before>0 and bu.actor_id=new.actor_id
      and bu.review_ref=new.review_reference and bu.held_before=new.reversed_at_credit
      and bu.book_count=new.unsettled_at_credit)) then
    raise exception 'Correction already has book cancellation' using errcode='23514';
  end if;
  if exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu where mu.case_id=c.id
    and not (new.decision='remaining_reversed' and mu.held_before>0 and mu.actor_id=new.actor_id
      and mu.review_ref=new.review_reference and mu.held_before=new.reversed_at_credit
      and mu.settled_at_credit=new.unsettled_at_credit)) then
    raise exception 'Correction already has membership cancellation' using errcode='23514';
  end if;
  if exists(select 1 from artales_economic_private.elapsed_membership_losses l where l.case_id=c.id
    and not (new.decision='remaining_reversed' and l.removed_at>0 and l.actor_id=new.actor_id
      and l.review_ref=new.review_reference and l.removed_at=new.reversed_at_credit
      and l.accepted_at=new.unsettled_at_credit)) then
    raise exception 'Correction already has accepted membership loss' using errcode='23514';
  end if;
  if new.decision='replacement_verified' and artales_economic_private.elapsed_membership_review_required(c.id) then
    raise exception 'Elapsed membership requires reviewed loss policy' using errcode='23514'; end if;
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

-- Separate the internal evidence snapshot from the ordinary offer gate.
create function artales_economic_private.reconciliation_snapshot_for_review(p_case_id uuid,p_actor_id uuid,p_user_id uuid)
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

revoke execute on function artales_economic_private.reconciliation_snapshot_for_review(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.reconciliation_snapshot_for_review(uuid,uuid,uuid) to service_role;
create or replace function artales_economic_private.reconciliation_snapshot(p_case_id uuid,p_actor_id uuid,p_user_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select case when not artales_economic_private.elapsed_membership_review_required(p_case_id)
   then artales_economic_private.reconciliation_snapshot_for_review(p_case_id,p_actor_id,p_user_id) end
$$;

-- Reuse exact benefit proof without running cancellation effects. For loss
-- require ALL consumed AT to be elapsed membership and all member units
-- used before the case was opened. No new rule for unused member unlocks.
create function artales_economic_private.membership_effect_manifest(p_case_id uuid,p_user_id uuid,s jsonb,p_elapsed boolean)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare x jsonb; mc jsonb; d public.reader_credit_ledger%rowtype;
 e public.reader_entitlements%rowtype; a public.reader_member_unlock_ledger%rowtype;
 m public.reader_member_unlock_ledger%rowtype; child public.reader_entitlements%rowtype;
 mem jsonb:='[]'; books jsonb:='[]'; allowances jsonb:='[]'; one_book jsonb;
 used bigint; remaining bigint; expected bigint; total_at bigint:=0; direct_count bigint:=0; child_count bigint:=0;
 return_plan jsonb; opened timestamptz;
begin
 if s is null or coalesce((s->>'memberships')::bigint,0)<=0 or jsonb_typeof(s->'allocations') is distinct from 'array' then return null; end if;
 if p_elapsed then
   select created_at into opened from public.artales_economic_correction_cases where id=p_case_id and reason='payment_failure';
   if not found or (s->>'books')::bigint<>0 then return null; end if;
   return_plan:='[]'::jsonb;
 else
   if artales_economic_private.elapsed_membership_review_required(p_case_id) then return null; end if;
   return_plan:=artales_economic_private.mixed_membership_return_plan(p_user_id,s);
   if return_plan is null or (jsonb_array_length(return_plan)>0 and s->'mixed_restore' is distinct from return_plan)
     then return null; end if;
 end if;
 for x in select value from jsonb_array_elements(s->'allocations') loop
   if x->>'source' is distinct from 'credit_spend' or coalesce((x->>'allocated_at')::bigint,0)<=0
     or (x->>'allocated_at')::bigint>(x->>'debit_at')::bigint
     or (x->>'kind' is distinct from 'membership_activation' and (x->>'allocated_at')::bigint is distinct from (x->>'debit_at')::bigint)
     then return null; end if;
   total_at:=total_at+(x->>'allocated_at')::bigint;
   if x->>'kind'='online_unlock_spend' then
     if p_elapsed then return null; end if;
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
   if p_elapsed and (e.expires_at>opened
     or exists(select 1 from artales_economic_private.membership_pauses p where p.entitlement_id=e.id)
     or exists(select 1 from artales_economic_private.at_allocations aa where aa.debit_id=d.id and aa.user_id=p_user_id
       and (aa.emission_id is null or (aa.emission_id::text<>s->>'emission_id'
         and not artales_economic_private.return_source_eligible(p_user_id,aa.emission_id))
         or exists(select 1 from artales_economic_private.at_allocation_returns rt where rt.debit_id=aa.debit_id and rt.emission_id=aa.emission_id))))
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

revoke execute on function artales_economic_private.membership_effect_manifest(uuid,uuid,jsonb,boolean) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_effect_manifest(uuid,uuid,jsonb,boolean) to service_role;
create or replace function artales_economic_private.membership_unwind_manifest(p_case_id uuid,p_user_id uuid,s jsonb)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select artales_economic_private.membership_effect_manifest(p_case_id,p_user_id,s,false)
$$;

-- Review fingerprint: canonical case/evidence, not a credential. Bind the
-- exact shown review to the active administrator and rederive under lock.
create function artales_economic_private.elapsed_loss_digest(p_case_id uuid,p_actor_id uuid,p_user_id uuid,s jsonb,m jsonb)
returns text language sql immutable strict security invoker set search_path=pg_catalog
as $$
 select encode(sha256(convert_to(jsonb_build_object('case_id',p_case_id,'actor_id',p_actor_id,
   'user_id',p_user_id,'snapshot',s,'manifest',m)::text,'UTF8')),'hex')
$$;
revoke execute on function artales_economic_private.elapsed_loss_digest(uuid,uuid,uuid,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.elapsed_loss_digest(uuid,uuid,uuid,jsonb,jsonb) to service_role;

-- Retention is an evidence count at closure, never a new wallet grant.
-- Spending after case opening is allowed by the approved post-expiry policy;
-- the current manifest changes, so the existing review digest requires refresh.
create function artales_economic_private.elapsed_loss_retained_unlocks(m jsonb)
returns bigint language sql immutable strict security invoker set search_path=pg_catalog
as $$
 select coalesce(sum((x->>'remaining')::bigint),0)::bigint from jsonb_array_elements(m->'allowances') x
$$;
revoke execute on function artales_economic_private.elapsed_loss_retained_unlocks(jsonb) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.elapsed_loss_retained_unlocks(jsonb) to service_role;
create function artales_economic_private.elapsed_membership_loss_display(p_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',l.id,'accepted_at',l.accepted_at,'removed_at',l.removed_at,
   'previously_reversed_at',l.previously_reversed_at,'membership_count',jsonb_array_length(l.manifest->'memberships'),
   'book_count',jsonb_array_length(l.manifest->'books'),
   'retained_unlocks',artales_economic_private.elapsed_loss_retained_unlocks(l.manifest),'recorded_at',l.created_at,'review_ref',l.review_ref,'review_digest',l.review_digest)
 from artales_economic_private.elapsed_membership_losses l where l.id=p_id
$$;
revoke execute on function artales_economic_private.elapsed_membership_loss_display(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.elapsed_membership_loss_display(uuid) to service_role;

create function public.artales_read_elapsed_membership_loss(p_actor_id uuid,p_case_id uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare u uuid; s jsonb; m jsonb; l uuid; base jsonb;
begin
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
   return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select o.user_id into u from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id where c.id=p_case_id;
 if not found then return jsonb_build_object('ok',false,'code','case_unavailable'); end if;
 base:=jsonb_build_object('ok',true,'case_id',p_case_id,'loss',null,'quote',null);
 select id into l from artales_economic_private.elapsed_membership_losses where case_id=p_case_id;
 if found then
   if not artales_economic_private.care_case_economically_closed(p_case_id) then return jsonb_build_object('ok',false,'code','incomplete_loss'); end if;
   return base||jsonb_build_object('status','closed','loss',artales_economic_private.elapsed_membership_loss_display(l));
 end if;
 if not artales_economic_private.elapsed_membership_review_required(p_case_id) then return base||jsonb_build_object('status','not_applicable'); end if;
 if artales_economic_private.care_case_economically_closed(p_case_id) then return base||jsonb_build_object('status','resolved_otherwise'); end if;
 s:=artales_economic_private.reconciliation_snapshot_for_review(p_case_id,p_actor_id,u);
 m:=artales_economic_private.membership_effect_manifest(p_case_id,u,s,true);
 if m is null or not exists(select 1 from public.profiles where id=u and is_active) then return base||jsonb_build_object('status','review_required'); end if;
 return base||jsonb_build_object('status','eligible','quote',jsonb_build_object('accepted_at',(s->>'consumed_at')::bigint,
   'removed_at',(s->>'held_at')::bigint,'previously_reversed_at',(s->>'reversed_at')::bigint,
   'membership_count',jsonb_array_length(m->'memberships'),'book_count',jsonb_array_length(m->'books'),
   'retained_unlocks',artales_economic_private.elapsed_loss_retained_unlocks(m),
   'review_digest',artales_economic_private.elapsed_loss_digest(p_case_id,p_actor_id,u,s,m)));
end;
$$;

create function artales_economic_private.guard_elapsed_membership_loss()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare u uuid; s jsonb; m jsonb;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Loss requires READ COMMITTED' using errcode='25000'; end if;
 select o.user_id into u from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id where c.id=new.case_id;
 if not found then raise exception 'Loss case unavailable' using errcode='23514'; end if;
 perform 1 from public.profiles where id in(new.actor_id,u) order by id for update;
 if new.review_attested is distinct from true
   or not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin')
   or not exists(select 1 from public.profiles where id=u and is_active)
   or not artales_economic_private.elapsed_membership_review_required(new.case_id)
   then raise exception 'Elapsed membership loss requires reviewed evidence' using errcode='23514'; end if;
 s:=artales_economic_private.reconciliation_snapshot_for_review(new.case_id,new.actor_id,u);
 perform 1 from public.reader_entitlements e where e.user_id=u and
   (e.id in(select (x->>'entitlement_id')::uuid from jsonb_array_elements(s->'allocations') x)
     or e.id in(select (mc->>'entitlement_id')::uuid from jsonb_array_elements(s->'allocations') x
       cross join lateral jsonb_array_elements(x->'member_claims') mc))
   order by e.id for update;
 m:=artales_economic_private.membership_effect_manifest(new.case_id,u,s,true);
 if s is null or m is null then raise exception 'Elapsed membership loss requires individual review' using errcode='23514'; end if;
 if new.review_digest is distinct from artales_economic_private.elapsed_loss_digest(new.case_id,new.actor_id,u,s,m)
   then raise exception 'Elapsed membership loss review changed' using errcode='23514'; end if;
 new.user_id:=u;new.snapshot:=s;new.manifest:=m;new.accepted_at:=(s->>'consumed_at')::bigint;
 new.removed_at:=(s->>'held_at')::bigint;new.previously_reversed_at:=(s->>'reversed_at')::bigint;new.created_at:=clock_timestamp();
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_elapsed_membership_loss() from public,anon,authenticated,service_role;
create trigger artales_guard_elapsed_membership_loss before insert on artales_economic_private.elapsed_membership_losses
for each row execute function artales_economic_private.guard_elapsed_membership_loss();

create function artales_economic_private.apply_elapsed_membership_loss()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare r jsonb;
begin
 if new.removed_at>0 then
   r:=public.artales_settle_economic_correction(new.case_id,new.actor_id,'remaining_reversed',new.review_ref,null,null,null);
   if r->>'code' is distinct from 'remaining_reversed' or (r->>'reversed_at_credit')::bigint is distinct from new.removed_at
     or (r->>'unsettled_at_credit')::bigint is distinct from new.accepted_at
     then raise exception 'Elapsed membership remaining AT reversal unconfirmed' using errcode='23514'; end if;
 end if;
 if not artales_economic_private.care_case_economically_closed(new.case_id) then raise exception 'Elapsed membership loss incomplete' using errcode='23514'; end if;
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
 values(new.user_id,'care:elapsed-membership-loss:'||new.id,'transaction',1,'Případ platby uzavřen','Payment issue closed',
   'Za skončené členství po vás nebudeme požadovat doplatek. Již odemčené knihy vám zůstávají.'||
   case when artales_economic_private.elapsed_loss_retained_unlocks(new.manifest)>0 then ' Nevyužitá členská odemčení vám také zůstávají.' else '' end||
   case when new.removed_at>0 then ' Odečetli jsme '||new.removed_at||' nepoužitých AT z dotčené platby.' else '' end,
   'We will not ask you to pay again for the expired membership. Your unlocked books remain available.'||
   case when artales_economic_private.elapsed_loss_retained_unlocks(new.manifest)>0 then ' You also keep your unused member unlocks.' else '' end||
   case when new.removed_at>0 then ' We removed '||new.removed_at||' unused AT from the affected payment.' else '' end,'membership');
 return new;
end;
$$;
revoke execute on function artales_economic_private.apply_elapsed_membership_loss() from public,anon,authenticated,service_role;
create trigger artales_apply_elapsed_membership_loss after insert on artales_economic_private.elapsed_membership_losses
for each row execute function artales_economic_private.apply_elapsed_membership_loss();

create function public.artales_confirm_elapsed_membership_loss(p_actor_id uuid,p_case_id uuid,p_review_ref text,p_attested boolean,p_review_digest text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare u uuid; l artales_economic_private.elapsed_membership_losses%rowtype; q jsonb;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Loss requires READ COMMITTED' using errcode='25000'; end if;
 if p_attested is distinct from true or p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$'
   or p_review_digest is null or p_review_digest !~ '^[0-9a-f]{64}$' then return jsonb_build_object('ok',false,'code','invalid_attestation'); end if;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select o.user_id into u from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id where c.id=p_case_id;
 if not found then return jsonb_build_object('ok',false,'code','case_unavailable'); end if;
 perform 1 from public.profiles where id in(p_actor_id,u) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into l from artales_economic_private.elapsed_membership_losses where case_id=p_case_id;
 if found then
   if l.actor_id is distinct from p_actor_id or l.review_ref is distinct from p_review_ref or l.review_digest is distinct from p_review_digest then return jsonb_build_object('ok',false,'code','loss_conflict'); end if;
 else
   q:=public.artales_read_elapsed_membership_loss(p_actor_id,p_case_id);
   if q->>'status' is distinct from 'eligible' then return jsonb_build_object('ok',false,'code','manual_benefit_review'); end if;
   if q->'quote'->>'review_digest' is distinct from p_review_digest then return jsonb_build_object('ok',false,'code','stale_review'); end if;
   insert into artales_economic_private.elapsed_membership_losses(case_id,actor_id,review_ref,review_attested,review_digest)
     values(p_case_id,p_actor_id,p_review_ref,p_attested,p_review_digest) returning * into l;
 end if;
 if not artales_economic_private.care_case_economically_closed(l.case_id) then raise exception 'Elapsed membership loss incomplete' using errcode='23514'; end if;
 return jsonb_build_object('ok',true,'code','commercial_loss_accepted','case_id',l.case_id,
   'loss',artales_economic_private.elapsed_membership_loss_display(l.id),'external_refund','not_performed');
end;
$$;
revoke execute on function public.artales_read_elapsed_membership_loss(uuid,uuid),public.artales_confirm_elapsed_membership_loss(uuid,uuid,text,boolean,text)
 from public,anon,authenticated,service_role;
grant execute on function public.artales_read_elapsed_membership_loss(uuid,uuid),public.artales_confirm_elapsed_membership_loss(uuid,uuid,text,boolean,text) to service_role;
create or replace function public.artales_dismiss_economic_correction(p_case_id uuid,p_actor_id uuid,p_review_reference text)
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
  if exists(select 1 from artales_economic_private.elapsed_membership_losses l where l.case_id=p_case_id) then
    return jsonb_build_object('ok',false,'code','resolution_conflict');
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=p_case_id;
  if found then
    if r.decision is distinct from 'dismissed_after_review' or r.actor_id is distinct from p_actor_id or r.review_reference is distinct from p_review_reference then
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

create or replace function artales_economic_private.reconciliation_offer_display(p_offer_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',f.id,'case_id',f.case_id,'version',f.version,'created_at',f.created_at,
   'issued_at',(f.snapshot->>'issued_at')::bigint,'held_at',(f.snapshot->>'held_at')::bigint,
   'reversed_at',(f.snapshot->>'reversed_at')::bigint,'consumed_at',(f.snapshot->>'consumed_at')::bigint,
   'replacement_minor',(f.snapshot->>'replacement_minor')::bigint,'currency',f.snapshot->>'currency',
   'books',(f.snapshot->>'books')::bigint,'memberships',(f.snapshot->>'memberships')::bigint,'member_books',(f.snapshot->>'member_books')::bigint,
   'choice',ch.choice,'recorded_at',ch.created_at,
   'commercial_loss',exists(select 1 from artales_economic_private.elapsed_membership_losses l where l.case_id=f.case_id
     and artales_economic_private.care_case_economically_closed(l.case_id)),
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
 if has_table_privilege('authenticated','artales_economic_private.elapsed_membership_losses','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('anon','artales_economic_private.elapsed_membership_losses','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('service_role','artales_economic_private.elapsed_membership_losses','UPDATE,DELETE,TRUNCATE')
  or has_function_privilege('authenticated','public.artales_confirm_elapsed_membership_loss(uuid,uuid,text,boolean,text)','execute')
  or has_function_privilege('anon','public.artales_read_elapsed_membership_loss(uuid,uuid)','execute')
  or not has_function_privilege('service_role','public.artales_confirm_elapsed_membership_loss(uuid,uuid,text,boolean,text)','execute')
  or has_function_privilege('service_role','artales_economic_private.apply_elapsed_membership_loss()','execute')
 then raise exception 'Unexpected elapsed membership loss ACL'; end if;
end;
$$;
