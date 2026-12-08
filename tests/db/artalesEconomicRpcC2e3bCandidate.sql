-- C2e.3b: reviewed cancellation of completely funded membership periods,
-- linked unused allowances and exact book grants; isolated candidate ONLY.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,public.reader_member_unlock_ledger,
 public.artales_economic_correction_resolutions,artales_economic_private.membership_pauses,
 artales_economic_private.membership_resumptions in share row exclusive mode;
create table artales_economic_private.reconciliation_membership_unwinds (
 id uuid primary key default gen_random_uuid(),
 case_id uuid not null unique references public.artales_economic_correction_cases(id),
 offer_id uuid not null unique references artales_economic_private.reconciliation_offers(id),
 user_id uuid not null,
 actor_id uuid not null,
 review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
 manifest jsonb not null check(jsonb_typeof(manifest)='object'),
 settled_at_credit bigint not null check(settled_at_credit>0),
 held_before bigint not null check(held_before>=0),
 reversed_before bigint not null check(reversed_before>=0),
 created_at timestamptz not null default clock_timestamp()
);
create index artales_membership_unwind_account_idx on artales_economic_private.reconciliation_membership_unwinds(user_id);
alter table artales_economic_private.reconciliation_membership_unwinds enable row level security;
revoke all on artales_economic_private.reconciliation_membership_unwinds from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.reconciliation_membership_unwinds to service_role;

-- No rewriting original paid periods. A permanent terminal exclusion is
-- keyed by original grant identity, with full immutable evidence.
create function artales_economic_private.membership_is_cancelled(p_entitlement_id uuid,p_user_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu
  cross join lateral jsonb_array_elements(mu.manifest->'memberships') g
  where mu.user_id=p_user_id and g->>'id'=p_entitlement_id::text)
$$;
revoke execute on function artales_economic_private.membership_is_cancelled(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_is_cancelled(uuid,uuid) to service_role;

-- Re-derive all effects from the CURRENT accepted evidence. Only complete
-- funding of each debit from the one original payment; no guessed split.
-- Historical member allowance is reconciled to its exact used/unused units.
create function artales_economic_private.membership_unwind_manifest(p_case_id uuid,p_user_id uuid,s jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare x jsonb; mc jsonb; d public.reader_credit_ledger%rowtype;
 e public.reader_entitlements%rowtype; a public.reader_member_unlock_ledger%rowtype;
 m public.reader_member_unlock_ledger%rowtype; child public.reader_entitlements%rowtype;
 mem jsonb:='[]'; books jsonb:='[]'; allowances jsonb:='[]'; one_book jsonb;
 used bigint; remaining bigint; expected bigint; total_at bigint:=0; direct_count bigint:=0; child_count bigint:=0;
begin
 if s is null or coalesce((s->>'memberships')::bigint,0)<=0 or jsonb_typeof(s->'allocations') is distinct from 'array' then return null; end if;
 for x in select value from jsonb_array_elements(s->'allocations') loop
   if x->>'source' is distinct from 'credit_spend' or (x->>'allocated_at')::bigint is distinct from (x->>'debit_at')::bigint
     or coalesce((x->>'allocated_at')::bigint,0)<=0 then return null; end if;
   total_at:=total_at+(x->>'allocated_at')::bigint;
   if x->>'kind'='online_unlock_spend' then
     one_book:=artales_economic_private.book_unwind_grants(p_user_id,s||jsonb_build_object('allocations',jsonb_build_array(x),'consumed_at',1,'memberships',0,'member_books',0));
     if one_book is null then return null; end if;
     books:=books||one_book;direct_count:=direct_count+1;continue;
   end if;
   if x->>'kind' is distinct from 'membership_activation' then return null; end if;
   select * into d from public.reader_credit_ledger where id::text=x->>'debit_id' and user_id=p_user_id;
   if not found or d.source<>'credit_spend' or d.credit_type<>'at_credit' or d.amount>=0
     or d.metadata->>'kind' is distinct from 'membership_activation' or -d.amount::bigint is distinct from (x->>'allocated_at')::bigint
     or (select coalesce(sum(aa.quantity),0) from artales_economic_private.at_allocations aa
          where aa.debit_id=d.id and aa.user_id=p_user_id and aa.emission_id::text=s->>'emission_id')<>-d.amount::bigint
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
 return jsonb_build_object('memberships',mem,'books',books,'allowances',allowances);
end;
$$;
revoke execute on function artales_economic_private.membership_unwind_manifest(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_unwind_manifest(uuid,uuid,jsonb) to service_role;

-- The append-only event closes economically only after its full effects
-- exist. Later repurchases with a different funding identity are allowed.
create function artales_economic_private.membership_unwind_effects_complete(p_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu where mu.id=p_id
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
revoke execute on function artales_economic_private.membership_unwind_effects_complete(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_unwind_effects_complete(uuid) to service_role;

create or replace function artales_economic_private.care_case_economically_closed(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
  select exists(
    select 1 from public.artales_economic_correction_cases c
    join public.orders o on o.id=c.order_id
    where c.id=p_case_id and o.metadata->>'economic_correction_case_id'=c.id::text
      and (exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu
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
create or replace function artales_economic_private.effective_membership_periods(p_user_id uuid)
returns table(id uuid,starts_at timestamptz,expires_at timestamptz,metadata jsonb)
language sql stable security invoker set search_path=pg_catalog
as $$
 select e.id,coalesce(r.effective_start,e.starts_at),coalesce(r.effective_end,e.expires_at),e.metadata
 from public.reader_entitlements e
 left join artales_economic_private.membership_pauses p on p.entitlement_id=e.id and p.user_id=e.user_id
 left join artales_economic_private.membership_resumptions r on r.pause_id=p.id
 where e.user_id=p_user_id and e.entitlement_type='membership_access' and e.is_active
   and (p.id is null or r.pause_id is not null)
   and not artales_economic_private.membership_is_cancelled(e.id,e.user_id)
$$;
create or replace function artales_economic_private.membership_case_pending(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.membership_pauses mp where mp.case_id=p_case_id
   and not exists(select 1 from artales_economic_private.membership_resumptions mr where mr.pause_id=mp.id)
   and not artales_economic_private.membership_is_cancelled(mp.entitlement_id,mp.user_id))
$$;
-- C2e.2a isolated PG17 candidate. No production migration or automatic
-- suspension. Preserve original entitlement and immutable ledger terms.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,public.reader_member_unlock_ledger,
  public.artales_economic_correction_cases,public.artales_economic_correction_resolutions in share row exclusive mode;
create table artales_economic_private.membership_pauses (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references public.artales_economic_correction_cases(id),
  entitlement_id uuid not null unique references public.reader_entitlements(id),
  actor_id uuid not null,
  review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
  user_id uuid not null,
  debit_id uuid not null unique references public.reader_credit_ledger(id),
  allowance_id uuid unique references public.reader_member_unlock_ledger(id),
  plan text not null check(plan in ('basic','plus','library')),
  original_start timestamptz not null,
  original_end timestamptz not null,
  paused_at timestamptz not null,
  remaining_us bigint not null check(remaining_us>0),
  check(original_end>original_start and paused_at<original_end)
);
create table artales_economic_private.membership_resumptions (
  pause_id uuid primary key references artales_economic_private.membership_pauses(id),
  actor_id uuid not null,
  review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
  resumed_at timestamptz not null,
  effective_start timestamptz not null,
  effective_end timestamptz not null,
  check(effective_end>effective_start and effective_start>=resumed_at)
);
create index artales_membership_pause_account_idx on artales_economic_private.membership_pauses(user_id);
create index artales_membership_pause_case_idx on artales_economic_private.membership_pauses(case_id);
alter table artales_economic_private.membership_pauses enable row level security;
alter table artales_economic_private.membership_resumptions enable row level security;
revoke all on artales_economic_private.membership_pauses,artales_economic_private.membership_resumptions from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.membership_pauses,artales_economic_private.membership_resumptions to service_role;

-- Exact UTC elapsed microseconds, not rounded days. Never accrue time
-- before the original start or after the original end.
create function artales_economic_private.membership_remaining_us(p_start timestamptz,p_end timestamptz,p_pause timestamptz)
returns bigint language sql immutable security invoker set search_path=pg_catalog
as $$ select greatest(0,extract(epoch from (p_end-greatest(p_start,p_pause)))*1000000)::bigint $$;

create function artales_economic_private.effective_membership_periods(p_user_id uuid)
returns table(id uuid,starts_at timestamptz,expires_at timestamptz,metadata jsonb)
language sql stable security invoker set search_path=pg_catalog
as $$
 select e.id,coalesce(r.effective_start,e.starts_at),coalesce(r.effective_end,e.expires_at),e.metadata
 from public.reader_entitlements e
 left join artales_economic_private.membership_pauses p on p.entitlement_id=e.id and p.user_id=e.user_id
 left join artales_economic_private.membership_resumptions r on r.pause_id=p.id
 where e.user_id=p_user_id and e.entitlement_type='membership_access' and e.is_active
   and (p.id is null or r.pause_id is not null)
$$;
create function artales_economic_private.member_allowance_is_paused(p_id uuid,p_user_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.membership_pauses p where p.allowance_id=p_id and p.user_id=p_user_id
   and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)
   and not artales_economic_private.membership_is_cancelled(p.entitlement_id,p.user_id))
$$;
create function artales_economic_private.paused_member_allowance(p_user_id uuid)
returns bigint language sql stable security invoker set search_path=pg_catalog
as $$
 select coalesce(sum(artales_economic_private.member_emission_remaining(p.allowance_id,p.user_id)),0)::bigint
 from artales_economic_private.membership_pauses p where p.user_id=p_user_id and p.allowance_id is not null
   and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)
$$;
revoke execute on function artales_economic_private.membership_remaining_us(timestamptz,timestamptz,timestamptz),
 artales_economic_private.effective_membership_periods(uuid),artales_economic_private.member_allowance_is_paused(uuid,uuid),
 artales_economic_private.paused_member_allowance(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_remaining_us(timestamptz,timestamptz,timestamptz),
 artales_economic_private.effective_membership_periods(uuid),artales_economic_private.member_allowance_is_paused(uuid,uuid),
 artales_economic_private.paused_member_allowance(uuid) to service_role;

-- Enforce exact owner, current payment_failure evidence, entire original
-- debit funded by this one disputed purchase, and matching immutable grant.
-- Mixed funding/overlap/expired entitlement remain review-only. Clock and
-- duration are database-derived even for direct trusted INSERT.
create function artales_economic_private.guard_membership_pause()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare e public.reader_entitlements%rowtype; d public.reader_credit_ledger%rowtype;
 c public.artales_economic_correction_cases%rowtype; u uuid; s jsonb; a uuid; t timestamptz;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Membership pause requires READ COMMITTED' using errcode='25000'; end if;
 select o.user_id into u from public.artales_economic_correction_cases q join public.orders o on o.id=q.order_id where q.id=new.case_id;
 if u is null then raise exception 'Membership pause case unavailable' using errcode='23514'; end if;
 perform 1 from public.profiles where id in (new.actor_id,u) order by id for update;
 if not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin')
   or not exists(select 1 from public.profiles where id=u and is_active and role::text='reader') then
   raise exception 'Membership pause actor or account invalid' using errcode='23514'; end if;
 select * into c from public.artales_economic_correction_cases where id=new.case_id;
 s:=artales_economic_private.reconciliation_snapshot(new.case_id,new.actor_id,u);
 if s is null or c.reason<>'payment_failure' then raise exception 'Membership pause requires open evidenced payment failure' using errcode='23514'; end if;
 select * into e from public.reader_entitlements where id=new.entitlement_id and user_id=u for update;
 if not found or not e.is_active or e.entitlement_type<>'membership_access' or e.source<>'subscription_monthly'
   or e.work_id is not null or e.expires_at is null or e.expires_at<=e.starts_at
   or e.metadata->>'plan' is null or e.metadata->>'plan' not in ('basic','plus','library') then
   raise exception 'Membership pause requires current paid period' using errcode='23514'; end if;
 select * into d from public.reader_credit_ledger where id::text=e.metadata->'economic_funding_v1'->>'debit_id' and user_id=u;
 if not found or d.source<>'credit_spend' or d.credit_type<>'at_credit' or d.amount>=0 or d.metadata->>'kind' is distinct from 'membership_activation'
   or e.metadata->'economic_funding_v1' is distinct from jsonb_build_object('ledger','at','debit_id',d.id)
   or d.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from e.id::text
   or d.metadata->>'plan' is distinct from e.metadata->>'plan'
   or e.starts_at is distinct from (d.metadata->>'starts_at')::timestamptz
   or e.expires_at is distinct from (d.metadata->>'expires_at')::timestamptz
   or (select coalesce(sum(quantity),0) from artales_economic_private.at_allocations where debit_id=d.id and emission_id=c.emission_id and user_id=u)<>-d.amount::bigint
   or (select coalesce(sum(quantity),0) from artales_economic_private.at_allocations where debit_id=d.id and user_id=u)<>-d.amount::bigint
   then raise exception 'Membership funding requires individual review' using errcode='23514'; end if;
 a:=(d.metadata->'economic_benefit_v1'->>'allowance_id')::uuid;
 if (d.metadata->'economic_request'->>'member_unlocks')::integer>0 then
   if a is null or not exists(select 1 from public.reader_member_unlock_ledger l where l.id=a and l.user_id=u
     and l.source='membership_activation' and l.amount::text=d.metadata->'economic_request'->>'member_unlocks'
     and l.metadata->'economic_funding_v1'=jsonb_build_object('ledger','at','debit_id',d.id))
     or artales_economic_private.member_emission_remaining(a,u) is null then
     raise exception 'Membership allowance requires individual review' using errcode='23514'; end if;
 elsif a is not null then raise exception 'Unexpected membership allowance' using errcode='23514'; end if;
 t:=clock_timestamp();
 if e.expires_at<=t or exists(select 1 from artales_economic_private.membership_pauses p where p.entitlement_id=e.id)
   or exists(select 1 from artales_economic_private.effective_membership_periods(u) x where x.id<>e.id
     and (x.expires_at is null or x.expires_at>greatest(e.starts_at,t)) and x.starts_at<e.expires_at) then
   raise exception 'Expired, already paused or overlapping membership requires review' using errcode='23514'; end if;
 new.user_id:=u; new.debit_id:=d.id; new.allowance_id:=a; new.plan:=e.metadata->>'plan';
 new.original_start:=e.starts_at; new.original_end:=e.expires_at; new.paused_at:=t;
 new.remaining_us:=artales_economic_private.membership_remaining_us(e.starts_at,e.expires_at,t);
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_membership_pause() from public,anon,authenticated,service_role;
create trigger artales_guard_membership_pause before insert on artales_economic_private.membership_pauses
for each row execute function artales_economic_private.guard_membership_pause();

-- Do not modify the original paid terms or replace the grant underneath
-- an overlay. Shared account lock also serializes other membership writes.
create function artales_economic_private.guard_membership_overlay_identity()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
 if new.entitlement_type='membership_access' then
   perform 1 from public.profiles where id=new.user_id for update;
   if tg_op='UPDATE' and exists(select 1 from artales_economic_private.membership_pauses p where p.entitlement_id=old.id)
     and row(new.id,new.user_id,new.entitlement_type,new.source,new.is_active,new.starts_at,new.expires_at,new.metadata)
       is distinct from row(old.id,old.user_id,old.entitlement_type,old.source,old.is_active,old.starts_at,old.expires_at,old.metadata)
     then raise exception 'Paused membership original grant is immutable' using errcode='23514'; end if;
   if tg_op='INSERT' and exists(select 1 from artales_economic_private.membership_pauses p where p.user_id=new.user_id
     and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id))
     then raise exception 'New membership requires resolving paused periods' using errcode='23514'; end if;
 end if;
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_membership_overlay_identity() from public,anon,authenticated,service_role;
create trigger artales_membership_overlay_identity before insert or update on public.reader_entitlements
for each row execute function artales_economic_private.guard_membership_overlay_identity();

-- Resume only after positive case closure. No new grant, no reissue of
-- allowance. Schedule behind untouched current/future periods and preserve
-- the original start floor. Multiple pauses of same case resume oldest first.
create function artales_economic_private.guard_membership_resume()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare p artales_economic_private.membership_pauses%rowtype; t timestamptz; tail timestamptz;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Membership resume requires READ COMMITTED' using errcode='25000'; end if;
 select * into p from artales_economic_private.membership_pauses where id=new.pause_id;
 if not found then raise exception 'Membership pause unavailable' using errcode='23514'; end if;
 perform 1 from public.profiles where id in (new.actor_id,p.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin')
   or not exists(select 1 from public.profiles where id=p.user_id and is_active and role::text='reader') then
   raise exception 'Membership resume actor or account invalid' using errcode='23514'; end if;
 if not artales_economic_private.care_case_economically_closed(p.case_id)
   or exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)
   or exists(select 1 from artales_economic_private.membership_pauses q where q.case_id=p.case_id
     and (q.original_start,q.id)<(p.original_start,p.id)
     and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=q.id)) then
   raise exception 'Membership settlement or earlier pause unresolved' using errcode='23514'; end if;
 -- A subsequently disputed substitute funding source is not safe to restore.
 if exists(select 1 from artales_economic_private.reconciliation_credit_followups f
   cross join lateral artales_economic_private.credit_funding_edges(f.id) x
   join public.artales_economic_correction_cases c on c.emission_id=x.source_emission_id
   where f.case_id=p.case_id and x.original_debit_id=p.debit_id
     and not artales_economic_private.care_case_economically_closed(c.id)) then
   raise exception 'Membership replacement funding requires review' using errcode='23514'; end if;
 t:=clock_timestamp();
 if exists(select 1 from artales_economic_private.effective_membership_periods(p.user_id) e where e.expires_at is null) then
   raise exception 'Indefinite membership requires individual review' using errcode='23514'; end if;
 select max(e.expires_at) into tail from artales_economic_private.effective_membership_periods(p.user_id) e where e.expires_at>t;
 new.resumed_at:=t;
 new.effective_start:=greatest(t,p.original_start,tail);
 new.effective_end:=new.effective_start+p.remaining_us*interval '1 microsecond';
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_membership_resume() from public,anon,authenticated,service_role;
create trigger artales_guard_membership_resume before insert on artales_economic_private.membership_resumptions
for each row execute function artales_economic_private.guard_membership_resume();

create function artales_economic_private.notify_membership_pause()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
 values(new.user_id,'membership:pause:'||new.id,'information',1,'Členství je pozastavené','Membership paused',
   'Kvůli problému s platbou jsme toto členství dočasně pozastavili. Zbývající čas vám zůstává. Ostatní nákupy jsme nezrušili.',
   'We have temporarily paused this membership because of a payment issue. Your remaining time is saved. We have not cancelled your other purchases.','membership');
 return new;
end;
$$;
revoke execute on function artales_economic_private.notify_membership_pause() from public,anon,authenticated,service_role;
create trigger artales_notify_membership_pause after insert on artales_economic_private.membership_pauses
for each row execute function artales_economic_private.notify_membership_pause();
create function artales_economic_private.notify_membership_resume()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare u uuid;
begin
 select user_id into strict u from artales_economic_private.membership_pauses where id=new.pause_id;
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
 values(u,'membership:resume:'||new.pause_id,'information',1,'Členství obnoveno','Membership restored',
   'Zbývající čas členství jsme vám vrátili. Pokud máte další zaplacené období, obnovené členství začne až po něm.',
   'We have restored your remaining membership time. If you have another paid period, the restored membership will start after it.','membership');
 return new;
end;
$$;
revoke execute on function artales_economic_private.notify_membership_resume() from public,anon,authenticated,service_role;
create trigger artales_notify_membership_resume after insert on artales_economic_private.membership_resumptions
for each row execute function artales_economic_private.notify_membership_resume();

create function artales_economic_private.membership_pause_display(p_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',p.id,'case_id',p.case_id,'entitlement_id',p.entitlement_id,'plan',p.plan,
   'original_start',p.original_start,'original_end',p.original_end,'paused_at',p.paused_at,'remaining_us',p.remaining_us::text,
   'resumed_at',r.resumed_at,'effective_start',r.effective_start,'effective_end',r.effective_end)
 from artales_economic_private.membership_pauses p left join artales_economic_private.membership_resumptions r on r.pause_id=p.id where p.id=p_id
$$;
revoke execute on function artales_economic_private.membership_pause_display(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_pause_display(uuid) to service_role;

create function public.artales_pause_membership(p_actor_id uuid,p_case_id uuid,p_entitlement_id uuid,p_review_ref text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare u uuid; p artales_economic_private.membership_pauses%rowtype;
begin
 if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
 select o.user_id into u from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id where c.id=p_case_id;
 perform 1 from public.profiles where id in (p_actor_id,u) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into p from artales_economic_private.membership_pauses where entitlement_id=p_entitlement_id;
 if found then
   if p.case_id is distinct from p_case_id or p.actor_id is distinct from p_actor_id or p.review_ref is distinct from p_review_ref then
     return jsonb_build_object('ok',false,'code','pause_conflict'); end if;
 else
   insert into artales_economic_private.membership_pauses(case_id,entitlement_id,actor_id,review_ref)
     values(p_case_id,p_entitlement_id,p_actor_id,p_review_ref) returning * into p;
 end if;
 return jsonb_build_object('ok',true,'code','pause_recorded','pause',artales_economic_private.membership_pause_display(p.id));
end;
$$;
create function public.artales_resume_membership(p_actor_id uuid,p_pause_id uuid,p_review_ref text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare p artales_economic_private.membership_pauses%rowtype; r artales_economic_private.membership_resumptions%rowtype;
begin
 if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
 select * into p from artales_economic_private.membership_pauses where id=p_pause_id;
 if not found then return jsonb_build_object('ok',false,'code','pause_unavailable'); end if;
 perform 1 from public.profiles where id in (p_actor_id,p.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into r from artales_economic_private.membership_resumptions where pause_id=p.id;
 if found then
   if r.actor_id is distinct from p_actor_id or r.review_ref is distinct from p_review_ref then return jsonb_build_object('ok',false,'code','resume_conflict'); end if;
 else
   insert into artales_economic_private.membership_resumptions(pause_id,actor_id,review_ref) values(p.id,p_actor_id,p_review_ref);
 end if;
 return jsonb_build_object('ok',true,'code','resume_recorded','pause',artales_economic_private.membership_pause_display(p.id));
end;
$$;
create function public.artales_read_case_membership_pauses(p_actor_id uuid,p_case_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select case when exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')
   and exists(select 1 from public.artales_economic_correction_cases where id=p_case_id)
 then jsonb_build_object('ok',true,'case_id',p_case_id,'economic_closed',artales_economic_private.care_case_economically_closed(p_case_id),
   'pauses',coalesce((select jsonb_agg(artales_economic_private.membership_pause_display(p.id) order by p.original_start,p.id)
     from artales_economic_private.membership_pauses p where p.case_id=p_case_id),'[]'::jsonb))
 else jsonb_build_object('ok',false,'code','case_unavailable') end
$$;

-- All candidate reader access/spend and schedule paths use the same overlay.
create or replace function public.artales_guard_member_allowance()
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
    available:=available-artales_economic_private.paused_member_allowance(new.user_id);
    if available < -(new.amount::bigint) then raise exception 'Insufficient member allowance' using errcode='23514'; end if;
  elsif new.source='online_unlock_spend' then
    raise exception 'Invalid member unlock spend' using errcode='23514';
  end if;
  return new;
end;
$$;

create or replace function artales_economic_private.allocate_member_entry()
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
    where user_id=new.user_id and not artales_economic_private.member_allowance_is_paused(emission_id,new.user_id) order by allocation_order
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

  if exists(select 1 from artales_economic_private.membership_pauses p
    where p.user_id=p_user_id and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)) then
    return jsonb_build_object('ok',false,'code','membership_paused');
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
  from artales_economic_private.effective_membership_periods(p_user_id)
  where coalesce(expires_at, v_now) > v_now
    and coalesce(metadata->>'plan', '') <> p_tier
  order by expires_at desc nulls last
  limit 1;

  if v_existing_other is not null then
    return jsonb_build_object('ok', false, 'code', 'other_membership_active', 'active_tier', v_existing_other);
  end if;

  select max(expires_at)
    into v_base_start
  from artales_economic_private.effective_membership_periods(p_user_id)
  where coalesce(metadata->>'plan', '') = p_tier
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
    select 1 from artales_economic_private.effective_membership_periods(p_user_id)
    where starts_at <= v_now and (expires_at is null or expires_at > v_now)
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
    select 1 from artales_economic_private.effective_membership_periods(p_user_id)
    where starts_at <= v_now and (expires_at is null or expires_at > v_now)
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

  v_balance:=v_balance-artales_economic_private.paused_member_allowance(p_user_id);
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
  if exists(select 1 from artales_economic_private.effective_membership_periods(p_user_id)
    where starts_at<=v_now and (expires_at is null or expires_at>v_now) and metadata->>'plan'='library') then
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

create or replace function public.artales_read_wallet_totals(p_user_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with observed as materialized (select clock_timestamp() as at),
  account as (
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
    'member_unlock_balance',(m.balance-artales_economic_private.paused_member_allowance(account.id))::text,
    'held_member_unlocks',artales_economic_private.paused_member_allowance(account.id)::text,
    'library_access',exists(select 1 from artales_economic_private.effective_membership_periods(account.id) e
      where e.starts_at<=(select at from observed) and (e.expires_at is null or e.expires_at>(select at from observed)) and e.metadata->>'plan'='library'),
    'membership_pause_count',(select count(*)::text from artales_economic_private.membership_pauses p where p.user_id=account.id
      and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)),
    'gifted_at',a.gifted::text,'patronage_total_at',floor(a.gifted+s.minor/100)::text,
    'membership',(select jsonb_build_object('starts_at',e.starts_at,'expires_at',e.expires_at,'metadata',e.metadata)
       from artales_economic_private.effective_membership_periods(account.id) e
       where e.starts_at<=(select at from observed) and (e.expires_at is null or e.expires_at>(select at from observed))
       order by e.expires_at desc nulls last,e.id limit 1))
    from account cross join at_totals a cross join member_totals m cross join support s
      cross join lateral (select artales_economic_private.at_held_total(account.id) as quantity) h),
    jsonb_build_object('ok',false,'code','invalid_account'))
$$;

create or replace function artales_economic_private.evaluate_customer_care_event(
  p_actor_id uuid,p_task_id uuid,p_event_id uuid,p_expected_revision integer,
  p_kind text,p_evidence_ref text,p_observed_at timestamptz
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare t public.artales_customer_care_tasks%rowtype;
  e public.artales_customer_care_events%rowtype;
  prior public.artales_customer_care_events%rowtype;
  c public.artales_economic_correction_cases%rowtype;
  o public.orders%rowtype;
  p public.profiles%rowtype;
  v_user_id uuid;
  v_revision integer;
  v_locale text;
  v_digest text;
  v_version integer;
  v_due timestamptz;
  v_now timestamptz:=clock_timestamp();
begin
  if p_actor_id is null or p_task_id is null or p_event_id is null or p_expected_revision is null or p_expected_revision<0
    or p_kind is null or p_kind not in ('prepared','sent_attested','delivery_attested','contact_failed','reply_received','review_extended','review_completed') then
    return jsonb_build_object('ok',false,'code','invalid_event');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Care event requires READ COMMITTED' using errcode='25000'; end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into t from public.artales_customer_care_tasks where id=p_task_id;
  if not found then return jsonb_build_object('ok',false,'code','task_not_found'); end if;
  select * into c from public.artales_economic_correction_cases where id=t.case_id;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if v_user_id is null then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into o from public.orders where id=c.order_id for update;
  if not found or o.user_id is distinct from v_user_id or o.metadata->>'economic_correction_case_id' is distinct from c.id::text then
    return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  select * into e from public.artales_customer_care_events where id=p_event_id;
  if found then
    if e.task_id is distinct from t.id or e.actor_id is distinct from p_actor_id or e.kind is distinct from p_kind
      or e.revision<>p_expected_revision+1 or e.evidence_ref is distinct from p_evidence_ref or e.observed_at is distinct from p_observed_at then
      return jsonb_build_object('ok',false,'code','event_conflict'); end if;
    return jsonb_build_object('ok',true,'mode','replay','event_id',e.id,'revision',e.revision,'kind',e.kind);
  end if;
  select * into prior from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1;
  v_revision:=coalesce(prior.revision,0);
  if v_revision<>p_expected_revision then return jsonb_build_object('ok',false,'code','stale_task'); end if;
  if prior.kind='review_completed' then return jsonb_build_object('ok',false,'code','task_closed'); end if;
  select * into p from public.profiles where id=v_user_id;
  if p_kind='prepared' then
    if (prior.kind is not null and prior.kind not in ('prepared','contact_failed')) or p_evidence_ref is not null or p_observed_at is not null
      or not coalesce(p.is_active,false) or p.email is null or p.email !~ '^[^[:space:]@]+@[^[:space:]@]+$' then
      return jsonb_build_object('ok',false,'code','cannot_prepare'); end if;
    v_locale:=case when p.preferred_locale='cs' then 'cs' else 'en' end;
    v_digest:=artales_economic_private.care_recipient_digest(p.email);
    v_version:=1;
  else
    if p_evidence_ref is null or p_evidence_ref !~ '^[A-Za-z0-9._:-]{8,100}$'
      or p_observed_at is null or p_observed_at<t.created_at then
      return jsonb_build_object('ok',false,'code','invalid_evidence'); end if;
    if p_kind<>'review_extended' and p_observed_at>v_now then return jsonb_build_object('ok',false,'code','future_evidence'); end if;
    if p_kind='sent_attested' then
      if prior.kind is distinct from 'prepared' or p_observed_at<prior.recorded_at
        or not coalesce(p.is_active,false) or artales_economic_private.care_recipient_digest(p.email) is distinct from prior.recipient_digest then
        return jsonb_build_object('ok',false,'code','draft_changed'); end if;
      v_locale:=prior.locale; v_digest:=prior.recipient_digest; v_version:=prior.template_version;
    elsif p_kind='delivery_attested' then
      if prior.kind is distinct from 'sent_attested' or p_observed_at<prior.observed_at then
        return jsonb_build_object('ok',false,'code','delivery_not_supported'); end if;
      v_locale:=prior.locale; v_digest:=prior.recipient_digest; v_version:=prior.template_version;
      -- Operational review date only. No automatic timeout action or
      -- assertion that a legally effective notice was served.
      v_due:=p_observed_at+interval '336 hours';
    elsif p_kind='contact_failed' then
      if prior.kind is not null and prior.kind not in ('prepared','sent_attested','delivery_attested','review_extended','contact_failed') then
        return jsonb_build_object('ok',false,'code','invalid_transition'); end if;
    elsif p_kind='reply_received' then
      -- A late-entered actual reply cancels the pending review date.
      -- It is evidence of contact, NOT consent to debit or unwind.
      null;
    elsif p_kind='review_extended' then
      if prior.kind is null or prior.kind not in ('delivery_attested','review_extended')
        or prior.review_due_at is null or p_observed_at<=greatest(prior.review_due_at,v_now) then
        return jsonb_build_object('ok',false,'code','invalid_extension'); end if;
      v_due:=p_observed_at;
    elsif p_kind='review_completed' then
      if exists(select 1 from artales_economic_private.membership_pauses mp where mp.case_id=c.id
        and not exists(select 1 from artales_economic_private.membership_resumptions mr where mr.pause_id=mp.id)) then
        return jsonb_build_object('ok',false,'code','membership_pause_open'); end if;
      if not artales_economic_private.care_case_economically_closed(c.id) then
        return jsonb_build_object('ok',false,'code','economic_case_open'); end if;
    end if;
  end if;
  return jsonb_build_object('ok',true,'mode','new','event_id',p_event_id,'revision',v_revision+1,'kind',p_kind,
    'locale',v_locale,'recipient_digest',v_digest,'template_version',v_version,'review_due_at',v_due);
end;
$$;

do $$
declare f regprocedure;
begin
 foreach f in array array['public.artales_pause_membership(uuid,uuid,uuid,text)'::regprocedure,
  'public.artales_resume_membership(uuid,uuid,text)'::regprocedure,'public.artales_read_case_membership_pauses(uuid,uuid)'::regprocedure] loop
  execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
  execute format('grant execute on function %s to service_role',f);
  if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute') or not has_function_privilege('service_role',f,'execute')
   then raise exception 'Unexpected membership pause RPC grant'; end if;
 end loop;
 if has_table_privilege('authenticated','artales_economic_private.membership_pauses','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('anon','artales_economic_private.membership_pauses','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('authenticated','artales_economic_private.membership_resumptions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('anon','artales_economic_private.membership_resumptions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('service_role','artales_economic_private.membership_pauses','UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('service_role','artales_economic_private.membership_resumptions','UPDATE,DELETE,TRUNCATE')
  or has_function_privilege('service_role','artales_economic_private.guard_membership_pause()','execute') then raise exception 'Unexpected membership pause ACL'; end if;
end;
$$;

create or replace function public.artales_read_wallet_totals(p_user_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with observed as materialized (select clock_timestamp() as at),
  account as (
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
    'member_unlock_balance',(m.balance-artales_economic_private.paused_member_allowance(account.id))::text,
    'held_member_unlocks',artales_economic_private.paused_member_allowance(account.id)::text,
    'library_access',exists(select 1 from artales_economic_private.effective_membership_periods(account.id) e
      where e.starts_at<=(select at from observed) and (e.expires_at is null or e.expires_at>(select at from observed)) and e.metadata->>'plan'='library'),
    'membership_pause_count',(select count(*)::text from artales_economic_private.membership_pauses p where p.user_id=account.id
      and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)
      and not artales_economic_private.membership_is_cancelled(p.entitlement_id,p.user_id)),
    'gifted_at',a.gifted::text,'patronage_total_at',floor(a.gifted+s.minor/100)::text,
    'membership',(select jsonb_build_object('starts_at',e.starts_at,'expires_at',e.expires_at,'metadata',e.metadata)
       from artales_economic_private.effective_membership_periods(account.id) e
       where e.starts_at<=(select at from observed) and (e.expires_at is null or e.expires_at>(select at from observed))
       order by e.expires_at desc nulls last,e.id limit 1))
    from account cross join at_totals a cross join member_totals m cross join support s
      cross join lateral (select artales_economic_private.at_held_total(account.id) as quantity) h),
    jsonb_build_object('ok',false,'code','invalid_account'))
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

  if exists(select 1 from artales_economic_private.membership_pauses p
    where p.user_id=p_user_id and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)
      and not artales_economic_private.membership_is_cancelled(p.entitlement_id,p.user_id)) then
    return jsonb_build_object('ok',false,'code','membership_paused');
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
  from artales_economic_private.effective_membership_periods(p_user_id)
  where coalesce(expires_at, v_now) > v_now
    and coalesce(metadata->>'plan', '') <> p_tier
  order by expires_at desc nulls last
  limit 1;

  if v_existing_other is not null then
    return jsonb_build_object('ok', false, 'code', 'other_membership_active', 'active_tier', v_existing_other);
  end if;

  select max(expires_at)
    into v_base_start
  from artales_economic_private.effective_membership_periods(p_user_id)
  where coalesce(metadata->>'plan', '') = p_tier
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
create or replace function artales_economic_private.guard_membership_overlay_identity()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare changed boolean:=true;
begin
 if new.entitlement_type<>'membership_access' then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Membership write requires READ COMMITTED' using errcode='25000'; end if;
 perform 1 from public.profiles where id=new.user_id for update;
 if not found then raise exception 'Membership account unavailable' using errcode='23514'; end if;
 if tg_op='UPDATE' then
   changed:=row(new.id,new.user_id,new.work_id,new.entitlement_type,new.source,new.is_active,new.starts_at,new.expires_at,new.metadata)
     is distinct from row(old.id,old.user_id,old.work_id,old.entitlement_type,old.source,old.is_active,old.starts_at,old.expires_at,old.metadata);
   if changed and exists(select 1 from artales_economic_private.membership_pauses mp where mp.entitlement_id=old.id)
     then raise exception 'Paused membership original grant is immutable' using errcode='23514'; end if;
 end if;
 if changed and (tg_op='INSERT' or new.is_active) and exists(select 1 from artales_economic_private.membership_pauses mp
   where mp.user_id=new.user_id and not exists(select 1 from artales_economic_private.membership_resumptions mr where mr.pause_id=mp.id)
     and not artales_economic_private.membership_is_cancelled(mp.entitlement_id,mp.user_id))
   then raise exception 'New membership requires resolving paused periods' using errcode='23514'; end if;
 if changed and new.is_active and exists(select 1 from artales_economic_private.membership_pauses mp
   join artales_economic_private.membership_resumptions mr on mr.pause_id=mp.id
   where mp.user_id=new.user_id and mp.entitlement_id<>new.id and mr.effective_end>clock_timestamp()
     and (new.expires_at is null or new.expires_at>mr.effective_start) and new.starts_at<mr.effective_end)
   then raise exception 'Membership overlaps a restored period' using errcode='23514'; end if;
 return new;
end;
$$;
create or replace function artales_economic_private.guard_membership_resume()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare p artales_economic_private.membership_pauses%rowtype; t timestamptz; tail timestamptz;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Membership resume requires READ COMMITTED' using errcode='25000'; end if;
 select * into p from artales_economic_private.membership_pauses where id=new.pause_id;
 if not found then raise exception 'Membership pause unavailable' using errcode='23514'; end if;
 perform 1 from public.profiles where id in (new.actor_id,p.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin')
   or not exists(select 1 from public.profiles where id=p.user_id and is_active and role::text='reader') then
   raise exception 'Membership resume actor or account invalid' using errcode='23514'; end if;
 if artales_economic_private.membership_is_cancelled(p.entitlement_id,p.user_id) then
   raise exception 'Cancelled membership cannot be restored' using errcode='23514'; end if;
 if not artales_economic_private.care_case_economically_closed(p.case_id)
   or exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=p.id)
   or exists(select 1 from artales_economic_private.membership_pauses q where q.case_id=p.case_id
     and (q.original_start,q.id)<(p.original_start,p.id)
     and not exists(select 1 from artales_economic_private.membership_resumptions r where r.pause_id=q.id)) then
   raise exception 'Membership settlement or earlier pause unresolved' using errcode='23514'; end if;
 -- A subsequently disputed substitute funding source is not safe to restore.
 if exists(select 1 from artales_economic_private.reconciliation_credit_followups f
   cross join lateral artales_economic_private.credit_funding_edges(f.id) x
   join public.artales_economic_correction_cases c on c.emission_id=x.source_emission_id
   where f.case_id=p.case_id and x.original_debit_id=p.debit_id
     and not artales_economic_private.care_case_economically_closed(c.id)) then
   raise exception 'Membership replacement funding requires review' using errcode='23514'; end if;
 t:=clock_timestamp();
 if exists(select 1 from artales_economic_private.effective_membership_periods(p.user_id) e where e.expires_at is null) then
   raise exception 'Indefinite membership requires individual review' using errcode='23514'; end if;
 select max(e.expires_at) into tail from artales_economic_private.effective_membership_periods(p.user_id) e where e.expires_at>t;
 new.resumed_at:=t;
 new.effective_start:=greatest(t,p.original_start,tail);
 new.effective_end:=new.effective_start+p.remaining_us*interval '1 microsecond';
 return new;
end;
$$;
create or replace function artales_economic_private.evaluate_customer_care_event(
  p_actor_id uuid,p_task_id uuid,p_event_id uuid,p_expected_revision integer,
  p_kind text,p_evidence_ref text,p_observed_at timestamptz
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare t public.artales_customer_care_tasks%rowtype;
  e public.artales_customer_care_events%rowtype;
  prior public.artales_customer_care_events%rowtype;
  c public.artales_economic_correction_cases%rowtype;
  o public.orders%rowtype;
  p public.profiles%rowtype;
  v_user_id uuid;
  v_revision integer;
  v_locale text;
  v_digest text;
  v_version integer;
  v_due timestamptz;
  v_now timestamptz:=clock_timestamp();
begin
  if p_actor_id is null or p_task_id is null or p_event_id is null or p_expected_revision is null or p_expected_revision<0
    or p_kind is null or p_kind not in ('prepared','sent_attested','delivery_attested','contact_failed','reply_received','review_extended','review_completed') then
    return jsonb_build_object('ok',false,'code','invalid_event');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Care event requires READ COMMITTED' using errcode='25000'; end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into t from public.artales_customer_care_tasks where id=p_task_id;
  if not found then return jsonb_build_object('ok',false,'code','task_not_found'); end if;
  select * into c from public.artales_economic_correction_cases where id=t.case_id;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if v_user_id is null then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into o from public.orders where id=c.order_id for update;
  if not found or o.user_id is distinct from v_user_id or o.metadata->>'economic_correction_case_id' is distinct from c.id::text then
    return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  select * into e from public.artales_customer_care_events where id=p_event_id;
  if found then
    if e.task_id is distinct from t.id or e.actor_id is distinct from p_actor_id or e.kind is distinct from p_kind
      or e.revision<>p_expected_revision+1 or e.evidence_ref is distinct from p_evidence_ref or e.observed_at is distinct from p_observed_at then
      return jsonb_build_object('ok',false,'code','event_conflict'); end if;
    return jsonb_build_object('ok',true,'mode','replay','event_id',e.id,'revision',e.revision,'kind',e.kind);
  end if;
  select * into prior from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1;
  v_revision:=coalesce(prior.revision,0);
  if v_revision<>p_expected_revision then return jsonb_build_object('ok',false,'code','stale_task'); end if;
  if prior.kind='review_completed' then return jsonb_build_object('ok',false,'code','task_closed'); end if;
  select * into p from public.profiles where id=v_user_id;
  if p_kind='prepared' then
    if (prior.kind is not null and prior.kind not in ('prepared','contact_failed')) or p_evidence_ref is not null or p_observed_at is not null
      or not coalesce(p.is_active,false) or p.email is null or p.email !~ '^[^[:space:]@]+@[^[:space:]@]+$' then
      return jsonb_build_object('ok',false,'code','cannot_prepare'); end if;
    v_locale:=case when p.preferred_locale='cs' then 'cs' else 'en' end;
    v_digest:=artales_economic_private.care_recipient_digest(p.email);
    v_version:=1;
  else
    if p_evidence_ref is null or p_evidence_ref !~ '^[A-Za-z0-9._:-]{8,100}$'
      or p_observed_at is null or p_observed_at<t.created_at then
      return jsonb_build_object('ok',false,'code','invalid_evidence'); end if;
    if p_kind<>'review_extended' and p_observed_at>v_now then return jsonb_build_object('ok',false,'code','future_evidence'); end if;
    if p_kind='sent_attested' then
      if prior.kind is distinct from 'prepared' or p_observed_at<prior.recorded_at
        or not coalesce(p.is_active,false) or artales_economic_private.care_recipient_digest(p.email) is distinct from prior.recipient_digest then
        return jsonb_build_object('ok',false,'code','draft_changed'); end if;
      v_locale:=prior.locale; v_digest:=prior.recipient_digest; v_version:=prior.template_version;
    elsif p_kind='delivery_attested' then
      if prior.kind is distinct from 'sent_attested' or p_observed_at<prior.observed_at then
        return jsonb_build_object('ok',false,'code','delivery_not_supported'); end if;
      v_locale:=prior.locale; v_digest:=prior.recipient_digest; v_version:=prior.template_version;
      -- Operational review date only. No automatic timeout action or
      -- assertion that a legally effective notice was served.
      v_due:=p_observed_at+interval '336 hours';
    elsif p_kind='contact_failed' then
      if prior.kind is not null and prior.kind not in ('prepared','sent_attested','delivery_attested','review_extended','contact_failed') then
        return jsonb_build_object('ok',false,'code','invalid_transition'); end if;
    elsif p_kind='reply_received' then
      -- A late-entered actual reply cancels the pending review date.
      -- It is evidence of contact, NOT consent to debit or unwind.
      null;
    elsif p_kind='review_extended' then
      if prior.kind is null or prior.kind not in ('delivery_attested','review_extended')
        or prior.review_due_at is null or p_observed_at<=greatest(prior.review_due_at,v_now) then
        return jsonb_build_object('ok',false,'code','invalid_extension'); end if;
      v_due:=p_observed_at;
    elsif p_kind='review_completed' then
      if artales_economic_private.membership_case_pending(c.id) then
        return jsonb_build_object('ok',false,'code','membership_pause_open'); end if;
      if not artales_economic_private.care_case_economically_closed(c.id) then
        return jsonb_build_object('ok',false,'code','economic_case_open'); end if;
    end if;
  end if;
  return jsonb_build_object('ok',true,'mode','new','event_id',p_event_id,'revision',v_revision+1,'kind',p_kind,
    'locale',v_locale,'recipient_digest',v_digest,'template_version',v_version,'review_due_at',v_due);
end;
$$;
create or replace function artales_economic_private.membership_pause_display(p_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',p.id,'case_id',p.case_id,'entitlement_id',p.entitlement_id,'plan',p.plan,
   'original_start',p.original_start,'original_end',p.original_end,'paused_at',p.paused_at,'remaining_us',p.remaining_us::text,
   'cancelled_at',(select mu.created_at from artales_economic_private.reconciliation_membership_unwinds mu
      cross join lateral jsonb_array_elements(mu.manifest->'memberships') g where mu.user_id=p.user_id and g->>'id'=p.entitlement_id::text),
   'resumed_at',r.resumed_at,'effective_start',r.effective_start,'effective_end',r.effective_end)
 from artales_economic_private.membership_pauses p left join artales_economic_private.membership_resumptions r on r.pause_id=p.id where p.id=p_id
$$;
create or replace function public.artales_guard_member_allowance()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare available bigint;
begin
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Member allowance requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id=new.user_id and (new.amount>=0 or is_active) for update;
  if not found then raise exception 'Invalid member allowance account' using errcode='23514'; end if;
  if new.metadata->>'kind'='membership_cancel_allowance' then
    if new.source<>'admin_adjustment' or new.amount>=0 or new.related_work_id is not null
      or not exists(select 1 from artales_economic_private.reconciliation_membership_unwinds mu
        cross join lateral jsonb_array_elements(mu.manifest->'allowances') x
        where mu.id::text=new.metadata->>'membership_unwind_id' and mu.user_id=new.user_id
          and x->>'id'=new.metadata->>'allowance_id' and (x->>'remaining')::bigint=-(new.amount::bigint)
          and artales_economic_private.member_emission_remaining((x->>'id')::uuid,new.user_id)=-(new.amount::bigint))
      then raise exception 'Member cancellation debit requires exact evidence' using errcode='23514'; end if;
    return new;
  end if;
  if new.amount<0 then
    if new.source<>'online_unlock_spend' or new.amount<>-1 then
      raise exception 'Member allowance correction requires separate policy' using errcode='23514';
    end if;
    select coalesce(sum(amount),0) into available from public.reader_member_unlock_ledger where user_id=new.user_id;
    available:=available-artales_economic_private.paused_member_allowance(new.user_id);
    if available < -(new.amount::bigint) then raise exception 'Insufficient member allowance' using errcode='23514'; end if;
  elsif new.source='online_unlock_spend' then
    raise exception 'Invalid member unlock spend' using errcode='23514';
  end if;
  return new;
end;
$$;
create or replace function artales_economic_private.allocate_member_entry()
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
  if new.metadata->>'kind'='membership_cancel_allowance' then
    if new.source<>'admin_adjustment' or artales_economic_private.member_emission_remaining((new.metadata->>'allowance_id')::uuid,new.user_id) is distinct from need
      then raise exception 'Member cancellation allocation mismatch' using errcode='23514'; end if;
    insert into artales_economic_private.member_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,(new.metadata->>'allowance_id')::uuid,need);
    return new;
  end if;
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
    where user_id=new.user_id and not artales_economic_private.member_allowance_is_paused(emission_id,new.user_id) order by allocation_order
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
          where ma.emission_id::text=d.metadata->'economic_benefit_v1'->>'allowance_id' and ma.user_id=e.user_id
            and m.source='online_unlock_spend')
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

create function artales_economic_private.validate_membership_unwind(p_actor_id uuid,p_case_id uuid,p_offer_id uuid)
returns text language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; code text;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Membership cancellation requires READ COMMITTED' using errcode='25000'; end if;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
 select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
 if not found then return 'offer_unavailable'; end if;
 perform 1 from public.profiles where id in(p_actor_id,f.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
 code:=artales_economic_private.reconciliation_choice_check(f.user_id,f.id,'unwind_review');
 if code<>'eligible' then return code; end if;
 if not exists(select 1 from artales_economic_private.reconciliation_choices ch where ch.offer_id=f.id
   and ch.user_id=f.user_id and ch.choice='unwind_review' and ch.accepted_snapshot=f.snapshot) then return 'consent_required'; end if;
 -- Shared account lock protects all ledger effects; lock candidate grants
 -- as well, including allowance-derived books, before deriving the manifest.
 perform 1 from public.reader_entitlements e where e.user_id=f.user_id
   and (e.id in(select (x->>'entitlement_id')::uuid from jsonb_array_elements(f.snapshot->'allocations') x)
     or e.id in(select (mc->>'entitlement_id')::uuid from jsonb_array_elements(f.snapshot->'allocations') x
       cross join lateral jsonb_array_elements(x->'member_claims') mc))
   order by e.id for update;
 if artales_economic_private.membership_unwind_manifest(f.case_id,f.user_id,f.snapshot) is null then return 'manual_benefit_review'; end if;
 return 'eligible';
end;
$$;
revoke execute on function artales_economic_private.validate_membership_unwind(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.validate_membership_unwind(uuid,uuid,uuid) to service_role;
create function artales_economic_private.guard_membership_unwind()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; code text;
begin
 code:=artales_economic_private.validate_membership_unwind(new.actor_id,new.case_id,new.offer_id);
 if code<>'eligible' then raise exception 'Membership cancellation rejected: %',code using errcode='23514'; end if;
 select * into strict f from artales_economic_private.reconciliation_offers where id=new.offer_id;
 new.user_id:=f.user_id;
 new.manifest:=artales_economic_private.membership_unwind_manifest(f.case_id,f.user_id,f.snapshot);
 new.settled_at_credit:=(f.snapshot->>'consumed_at')::bigint;
 new.held_before:=(f.snapshot->>'held_at')::bigint;
 new.reversed_before:=(f.snapshot->>'reversed_at')::bigint;
 new.created_at:=clock_timestamp();
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_membership_unwind() from public,anon,authenticated,service_role;
create trigger artales_guard_membership_unwind before insert on artales_economic_private.reconciliation_membership_unwinds
for each row execute function artales_economic_private.guard_membership_unwind();

-- Prevent reuse of old debit, including a member-funded book whose row
-- was later reused. A new paid or independent free grant is not blocked.
create function artales_economic_private.guard_cancelled_membership_funding()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
 if tg_op='UPDATE' and artales_economic_private.membership_is_cancelled(old.id,old.user_id)
   and to_jsonb(new) is distinct from to_jsonb(old) then raise exception 'Cancelled membership original grant is immutable' using errcode='23514'; end if;
 if new.is_active and new.metadata->'economic_funding_v1' is not null and exists(
   select 1 from artales_economic_private.reconciliation_membership_unwinds mu
    cross join lateral jsonb_array_elements((mu.manifest->'books')||(mu.manifest->'memberships')) g
    where mu.user_id=new.user_id and g->'metadata'->'economic_funding_v1'=new.metadata->'economic_funding_v1')
   then raise exception 'Cancelled membership purchase cannot reuse original debit' using errcode='23514'; end if;
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_cancelled_membership_funding() from public,anon,authenticated,service_role;
create trigger artales_guard_cancelled_membership_funding before insert or update on public.reader_entitlements
for each row execute function artales_economic_private.guard_cancelled_membership_funding();

create function artales_economic_private.apply_membership_unwind()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v jsonb; e uuid; n bigint; a jsonb; q bigint;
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
 if n<>jsonb_array_length(new.manifest->'books') or not artales_economic_private.membership_unwind_effects_complete(new.id)
   then raise exception 'Membership cancellation effects incomplete' using errcode='23514'; end if;
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
 values(new.user_id,'care:membership-cancel:'||new.id,'transaction',1,'Členství a nákupy zrušeny','Membership and purchases cancelled',
   'Podle vaší volby jsme zrušili členství a související nákupy z této platby, včetně nevyužitých odemčení. Ostatní nákupy jsme nezměnili.',
   'As requested, we cancelled the membership and related purchases from this payment, including unused member unlocks. Your other purchases are unchanged.','reconciliation');
 return new;
end;
$$;
revoke execute on function artales_economic_private.apply_membership_unwind() from public,anon,authenticated,service_role;
create trigger artales_apply_membership_unwind after insert on artales_economic_private.reconciliation_membership_unwinds
for each row execute function artales_economic_private.apply_membership_unwind();

create function public.artales_confirm_membership_unwind(p_actor_id uuid,p_case_id uuid,p_offer_id uuid,p_review_ref text)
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
   'removed_at',mu.held_before,'external_refund','not_performed');
end;
$$;
revoke execute on function public.artales_confirm_membership_unwind(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.artales_confirm_membership_unwind(uuid,uuid,uuid,text) to service_role;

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
   'membership_unwind_eligible',artales_economic_private.membership_unwind_manifest(f.case_id,f.user_id,f.snapshot) is not null,
   'membership_unwind',case when mu.id is not null then jsonb_build_object('id',mu.id,
      'membership_count',jsonb_array_length(mu.manifest->'memberships'),'book_count',jsonb_array_length(mu.manifest->'books'),
      'removed_unlocks',(select coalesce(sum((x->>'remaining')::bigint),0) from jsonb_array_elements(mu.manifest->'allowances') x),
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
 if has_function_privilege('anon','public.artales_confirm_membership_unwind(uuid,uuid,uuid,text)','execute')
  or has_function_privilege('authenticated','public.artales_confirm_membership_unwind(uuid,uuid,uuid,text)','execute')
  or not has_function_privilege('service_role','public.artales_confirm_membership_unwind(uuid,uuid,uuid,text)','execute')
  or has_table_privilege('anon','artales_economic_private.reconciliation_membership_unwinds','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('authenticated','artales_economic_private.reconciliation_membership_unwinds','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('service_role','artales_economic_private.reconciliation_membership_unwinds','UPDATE,DELETE,TRUNCATE')
  or has_function_privilege('service_role','artales_economic_private.apply_membership_unwind()','execute')
 then raise exception 'Unexpected membership cancellation ACL'; end if;
end;
$$;
