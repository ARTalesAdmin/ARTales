-- C2e.3a: customer-approved cancellation of directly funded books ONLY.
-- Isolated candidate, no live migration, external payment or automated sanction.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,public.reader_credit_ledger,
 public.artales_economic_correction_resolutions,artales_economic_private.reconciliation_offers,
 artales_economic_private.reconciliation_choices in share row exclusive mode;
create table artales_economic_private.reconciliation_book_unwinds (
 id uuid primary key default gen_random_uuid(),
 case_id uuid not null unique references public.artales_economic_correction_cases(id),
 offer_id uuid not null unique references artales_economic_private.reconciliation_offers(id),
 user_id uuid not null,
 actor_id uuid not null,
 review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
 grants jsonb not null check(jsonb_typeof(grants)='array'),
 book_count bigint not null check(book_count>0 and book_count=jsonb_array_length(grants)),
 held_before bigint not null check(held_before>=0),
 reversed_before bigint not null check(reversed_before>=0),
 created_at timestamptz not null default clock_timestamp()
);
alter table artales_economic_private.reconciliation_book_unwinds enable row level security;
revoke all on artales_economic_private.reconciliation_book_unwinds from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.reconciliation_book_unwinds to service_role;

-- Every consumed AT must be a complete one-AT book debit of this source.
-- The live grant must still be exactly the original funded purchase.
-- Snapshot the original grant because a subsequent new purchase can
-- legitimately reuse the current entitlement row (with a NEW debit).
create function artales_economic_private.book_unwind_grants(p_user_id uuid,s jsonb)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 with inputs as (
   select x from jsonb_array_elements(case when jsonb_typeof(s->'allocations')='array'
     then s->'allocations' else '[]'::jsonb end) x
 ), matched as (
   select e.* from inputs i
   join public.reader_credit_ledger d on d.id::text=i.x->>'debit_id' and d.user_id=p_user_id
   join public.reader_entitlements e on e.id::text=i.x->>'entitlement_id' and e.user_id=p_user_id
   where i.x->>'source'='credit_spend' and i.x->>'kind'='online_unlock_spend'
     and i.x->>'allocated_at'='1' and i.x->>'debit_at'='1'
     and i.x->>'allowance_id' is null and i.x->'member_claims'='[]'::jsonb
     and d.credit_type='at_credit' and d.source='credit_spend' and d.amount=-1
     and d.metadata->>'kind'='online_unlock_spend'
     and d.metadata->'economic_benefit_v1'->>'entitlement_id'=e.id::text
     and d.metadata->>'work_id'=e.work_id::text
     and e.entitlement_type='online_read' and e.source='credit_spend' and e.is_active and e.expires_at is null
     and e.starts_at=(d.metadata->'economic_benefit_v1'->>'granted_at')::timestamptz
     and e.metadata->'economic_funding_v1'=jsonb_build_object('ledger','at','debit_id',d.id)
     and exists(select 1 from artales_economic_private.at_allocations aa
       where aa.debit_id=d.id and aa.user_id=p_user_id and aa.emission_id::text=s->>'emission_id' and aa.quantity=1)
 )
 select case when (s->>'consumed_at')::bigint>0 and (s->>'memberships')::bigint=0
   and (s->>'member_books')::bigint=0
   and (select count(*) from inputs)=(s->>'consumed_at')::bigint
   and (select count(distinct id) from matched)=(s->>'consumed_at')::bigint
   and (select count(*) from matched)=(s->>'consumed_at')::bigint
   then (select jsonb_agg(to_jsonb(m) order by m.id) from matched m) end
$$;
revoke execute on function artales_economic_private.book_unwind_grants(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.book_unwind_grants(uuid,jsonb) to service_role;

create or replace function artales_economic_private.care_case_economically_closed(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
  select exists(
    select 1 from public.artales_economic_correction_cases c
    join public.orders o on o.id=c.order_id
    where c.id=p_case_id and o.metadata->>'economic_correction_case_id'=c.id::text
      and (exists(select 1 from artales_economic_private.reconciliation_book_unwinds bu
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

create function artales_economic_private.validate_book_unwind(p_actor_id uuid,p_case_id uuid,p_offer_id uuid)
returns text language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; code text;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Book cancellation requires READ COMMITTED' using errcode='25000'; end if;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
 select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
 if not found then return 'offer_unavailable'; end if;
 perform 1 from public.profiles where id in(p_actor_id,f.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
 code:=artales_economic_private.reconciliation_choice_check(f.user_id,f.id,'unwind_review');
 if code<>'eligible' then return code; end if;
 if not exists(select 1 from artales_economic_private.reconciliation_choices ch where ch.offer_id=f.id
   and ch.user_id=f.user_id and ch.choice='unwind_review' and ch.accepted_snapshot=f.snapshot) then return 'consent_required'; end if;
 if artales_economic_private.membership_case_pending(f.case_id) then return 'manual_benefit_review'; end if;
 perform 1 from public.reader_entitlements e where e.user_id=f.user_id
   and e.id in(select (x->>'entitlement_id')::uuid from jsonb_array_elements(f.snapshot->'allocations') x
     where x->>'entitlement_id' is not null) order by e.id for update;
 if artales_economic_private.book_unwind_grants(f.user_id,f.snapshot) is null then return 'manual_benefit_review'; end if;
 return 'eligible';
end;
$$;
revoke execute on function artales_economic_private.validate_book_unwind(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.validate_book_unwind(uuid,uuid,uuid) to service_role;

create function artales_economic_private.guard_book_unwind()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; code text;
begin
 code:=artales_economic_private.validate_book_unwind(new.actor_id,new.case_id,new.offer_id);
 if code<>'eligible' then raise exception 'Book cancellation rejected: %',code using errcode='23514'; end if;
 select * into strict f from artales_economic_private.reconciliation_offers where id=new.offer_id;
 new.user_id:=f.user_id;
 new.grants:=artales_economic_private.book_unwind_grants(f.user_id,f.snapshot);
 new.book_count:=(f.snapshot->>'consumed_at')::bigint;
 new.held_before:=(f.snapshot->>'held_at')::bigint;
 new.reversed_before:=(f.snapshot->>'reversed_at')::bigint;
 new.created_at:=clock_timestamp();
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_book_unwind() from public,anon,authenticated,service_role;
create trigger artales_guard_book_unwind before insert on artales_economic_private.reconciliation_book_unwinds
for each row execute function artales_economic_private.guard_book_unwind();

-- Store first, then execute exact effects in the same transaction. The
-- old paid debit may never be used to reactivate access, even if a later
-- independent grant reused this entitlement ID in the meantime.
create function artales_economic_private.guard_unwound_book_replay()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
 if new.is_active and new.entitlement_type='online_read' and new.metadata->'economic_funding_v1'->>'ledger'='at'
   and exists(select 1 from artales_economic_private.reconciliation_book_unwinds bu
      cross join lateral jsonb_array_elements(bu.grants) g
      where bu.user_id=new.user_id and g->'metadata'->'economic_funding_v1'=new.metadata->'economic_funding_v1')
   then raise exception 'Cancelled purchase cannot reuse original debit' using errcode='23514'; end if;
 return new;
end;
$$;
revoke execute on function artales_economic_private.guard_unwound_book_replay() from public,anon,authenticated,service_role;
create trigger artales_guard_unwound_book_replay before insert or update on public.reader_entitlements
for each row execute function artales_economic_private.guard_unwound_book_replay();

create function artales_economic_private.apply_book_unwind()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v jsonb; e uuid; n bigint;
begin
 if new.held_before>0 then
   v:=public.artales_settle_economic_correction(new.case_id,new.actor_id,'remaining_reversed',new.review_ref,null,null,null);
   if v->>'code' is distinct from 'remaining_reversed' or (v->>'reversed_at_credit')::bigint is distinct from new.held_before
     or (v->>'unsettled_at_credit')::bigint is distinct from new.book_count then raise exception 'Book cancellation remainder reversal unconfirmed' using errcode='23514'; end if;
 end if;
 select emission_id into strict e from public.artales_economic_correction_cases where id=new.case_id;
 if artales_economic_private.emission_remaining(e,new.user_id) is distinct from 0::bigint then
   raise exception 'Original AT remainder not removed' using errcode='23514'; end if;
 update public.reader_entitlements et set is_active=false,updated_at=clock_timestamp()
 from jsonb_array_elements(new.grants) g
 where et.id=(g->>'id')::uuid and et.user_id=new.user_id and et.is_active
   and to_jsonb(et)=g;
 get diagnostics n=row_count;
 if n<>new.book_count then raise exception 'Book cancellation grant mismatch' using errcode='23514'; end if;
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
 values(new.user_id,'care:book-cancel:'||new.id,'transaction',1,'Nákupy zrušeny','Purchases cancelled',
   'Podle vaší volby jsme zrušili knihy zakoupené z dotčené platby a odečetli její zbývající nepoužité AT. Ostatní nákupy jsme nezměnili. Knihy si můžete znovu odemknout.',
   'As requested, we cancelled the books bought with the affected payment and removed its remaining unused AT. Your other purchases are unchanged. You can unlock the books again.','reconciliation');
 return new;
end;
$$;
revoke execute on function artales_economic_private.apply_book_unwind() from public,anon,authenticated,service_role;
create trigger artales_apply_book_unwind after insert on artales_economic_private.reconciliation_book_unwinds
for each row execute function artales_economic_private.apply_book_unwind();

create function public.artales_confirm_book_unwind(p_actor_id uuid,p_case_id uuid,p_offer_id uuid,p_review_ref text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; bu artales_economic_private.reconciliation_book_unwinds%rowtype; code text;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Book cancellation requires READ COMMITTED' using errcode='25000'; end if;
 if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
 if not found then return jsonb_build_object('ok',false,'code','offer_unavailable'); end if;
 perform 1 from public.profiles where id in(p_actor_id,f.user_id) order by id for update;
 if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
 select * into bu from artales_economic_private.reconciliation_book_unwinds where case_id=p_case_id;
 if found then
   if bu.offer_id is distinct from p_offer_id or bu.actor_id is distinct from p_actor_id or bu.review_ref is distinct from p_review_ref then
     return jsonb_build_object('ok',false,'code','unwind_conflict'); end if;
 else
   code:=artales_economic_private.validate_book_unwind(p_actor_id,p_case_id,p_offer_id);
   if code<>'eligible' then return jsonb_build_object('ok',false,'code',code); end if;
   insert into artales_economic_private.reconciliation_book_unwinds(case_id,offer_id,actor_id,review_ref)
     values(p_case_id,p_offer_id,p_actor_id,p_review_ref) returning * into bu;
 end if;
 if not artales_economic_private.care_case_economically_closed(bu.case_id) then raise exception 'Book cancellation incomplete' using errcode='23514'; end if;
 return jsonb_build_object('ok',true,'code','books_cancelled','case_id',bu.case_id,'offer_id',bu.offer_id,'unwind_id',bu.id,
   'book_count',bu.book_count,'removed_at',bu.held_before,'external_refund','not_performed');
end;
$$;
revoke execute on function public.artales_confirm_book_unwind(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.artales_confirm_book_unwind(uuid,uuid,uuid,text) to service_role;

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
 left join artales_economic_private.reconciliation_book_unwinds bu on bu.offer_id=f.id where f.id=p_offer_id
$$;

do $$
begin
 if has_function_privilege('anon','public.artales_confirm_book_unwind(uuid,uuid,uuid,text)','execute')
  or has_function_privilege('authenticated','public.artales_confirm_book_unwind(uuid,uuid,uuid,text)','execute')
  or not has_function_privilege('service_role','public.artales_confirm_book_unwind(uuid,uuid,uuid,text)','execute')
  or has_table_privilege('anon','artales_economic_private.reconciliation_book_unwinds','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('authenticated','artales_economic_private.reconciliation_book_unwinds','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
  or has_table_privilege('service_role','artales_economic_private.reconciliation_book_unwinds','UPDATE,DELETE,TRUNCATE')
  or has_function_privilege('service_role','artales_economic_private.apply_book_unwind()','execute')
 then raise exception 'Unexpected book cancellation ACL'; end if;
end;
$$;
