-- C2e.1b.1 exact replacement payment after a prior partial reversal.
-- Isolated candidate only. Existing orders, resolution, ledger and grants
-- remain immutable. No new credit, cash transfer, or access mutation.
lock table public.profiles in exclusive mode;
lock table artales_economic_private.reconciliation_offers,artales_economic_private.reconciliation_choices,
  artales_economic_private.payment_identity_registry in share row exclusive mode;
create table artales_economic_private.reconciliation_payment_followups (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null unique references public.artales_economic_correction_cases(id),
  original_resolution_id uuid not null unique references public.artales_economic_correction_resolutions(id),
  offer_id uuid not null unique references artales_economic_private.reconciliation_offers(id),
  actor_id uuid not null,
  review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
  payment_id text not null check(payment_id ~ '^manual_qr_sha256:[0-9a-f]{64}$'),
  amount_minor integer not null check(amount_minor>0),
  currency text not null check(currency in ('EUR','CZK')),
  settled_at_credit bigint not null check(settled_at_credit>0),
  created_at timestamptz not null default clock_timestamp()
);
alter table artales_economic_private.reconciliation_payment_followups enable row level security;
revoke all on artales_economic_private.reconciliation_payment_followups from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.reconciliation_payment_followups to service_role;
alter table artales_economic_private.payment_identity_registry
  add column followup_id uuid unique references artales_economic_private.reconciliation_payment_followups(id),
  add constraint artales_payment_identity_single_resolution check(resolution_id is null or followup_id is null);

create or replace function artales_economic_private.care_case_economically_closed(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
  select exists(
    select 1 from public.artales_economic_correction_cases c
    join public.orders o on o.id=c.order_id
    where c.id=p_case_id and o.metadata->>'economic_correction_case_id'=c.id::text
      and ((c.outcome='internal_corrected' and exists(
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

create or replace function artales_economic_private.reconciliation_snapshot(p_case_id uuid,p_actor_id uuid,p_user_id uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare d jsonb; o public.orders%rowtype; i bigint; h bigint; r bigint; used_at bigint; minor numeric;
  a jsonb; allocated bigint; books bigint; memberships bigint; member_books bigint;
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
  return jsonb_build_object('issued_at',i,'held_at',h,'reversed_at',r,'consumed_at',used_at,
    'replacement_minor',case when mod(minor,i)=0 then (minor/i)::bigint end,'currency',o.currency,
    'books',books,'memberships',memberships,'member_books',member_books,
    'emission_id',d->>'emission_id','resolution_id',d->>'resolution_id','allocations',a,
    'original_minor',o.total_amount_cents);
end;
$$;

-- The private guard has the same account lock as the offer, customer
-- decision, correction, and wallet writers. Consent must be current.
create function artales_economic_private.validate_reconciliation_payment(
  p_actor_id uuid,p_case_id uuid,p_offer_id uuid,p_payment_id text,p_amount_minor integer,p_currency text
) returns text language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  o public.orders%rowtype;
begin
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Payment follow-up requires READ COMMITTED' using errcode='25000'; end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return 'invalid_actor'; end if;
  select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
  if not found then return 'offer_unavailable'; end if;
  perform 1 from public.profiles where id in (p_actor_id,f.user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')
    or not exists(select 1 from public.profiles where id=f.user_id and is_active) then return 'invalid_actor_or_account'; end if;
  if exists(select 1 from artales_economic_private.reconciliation_offers where case_id=f.case_id and version>f.version)
    or artales_economic_private.reconciliation_snapshot(f.case_id,f.actor_id,f.user_id) is distinct from f.snapshot then return 'stale_offer'; end if;
  if not exists(select 1 from artales_economic_private.reconciliation_choices ch
    where ch.offer_id=f.id and ch.user_id=f.user_id and ch.choice='replacement_payment' and ch.accepted_snapshot=f.snapshot) then return 'consent_required'; end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=f.case_id;
  if not found or r.decision<>'remaining_reversed' or r.unsettled_at_credit<=0
    or r.id::text is distinct from f.snapshot->>'resolution_id'
    or r.unsettled_at_credit is distinct from (f.snapshot->>'consumed_at')::bigint
    or r.reversed_at_credit is distinct from (f.snapshot->>'reversed_at')::bigint
    or (f.snapshot->>'held_at')::bigint<>0 then return 'not_partial_reversal'; end if;
  if p_payment_id is null or p_payment_id !~ '^manual_qr_sha256:[0-9a-f]{64}$'
    or p_amount_minor is null or p_amount_minor<=0 or p_currency is null or p_currency not in ('EUR','CZK') then return 'invalid_payment_evidence'; end if;
  if p_amount_minor::bigint is distinct from (f.snapshot->>'replacement_minor')::bigint
    or p_currency is distinct from f.snapshot->>'currency' then return 'payment_terms_mismatch'; end if;
  select o1.* into o from public.orders o1 join public.artales_economic_correction_cases c on c.order_id=o1.id where c.id=f.case_id;
  if not found or o.user_id is distinct from f.user_id or o.provider<>'manual_qr'
    or p_payment_id is not distinct from o.provider_payment_id then return 'payment_identity_conflict'; end if;
  return 'eligible';
end;
$$;
revoke execute on function artales_economic_private.validate_reconciliation_payment(uuid,uuid,uuid,text,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.validate_reconciliation_payment(uuid,uuid,uuid,text,integer,text) to service_role;

create function artales_economic_private.guard_reconciliation_payment()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare code text;
begin
  code:=artales_economic_private.validate_reconciliation_payment(new.actor_id,new.case_id,new.offer_id,new.payment_id,new.amount_minor,new.currency);
  if code<>'eligible' or not exists(select 1 from public.artales_economic_correction_resolutions r
    where r.id=new.original_resolution_id and r.case_id=new.case_id and r.decision='remaining_reversed'
      and r.unsettled_at_credit=new.settled_at_credit) then
    raise exception 'Payment follow-up rejected: %',code using errcode='23514';
  end if;
  new.created_at:=clock_timestamp();
  return new;
end;
$$;
revoke execute on function artales_economic_private.guard_reconciliation_payment() from public,anon,authenticated,service_role;
create trigger artales_guard_reconciliation_payment before insert on artales_economic_private.reconciliation_payment_followups
for each row execute function artales_economic_private.guard_reconciliation_payment();

-- Narrow private non-callable trigger, exactly one identity reservation.
-- The same primary key already protects original orders and C2d.2 replacements.
create function artales_economic_private.reserve_followup_payment()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
declare o uuid;
begin
  select order_id into strict o from public.artales_economic_correction_cases where id=new.case_id;
  insert into artales_economic_private.payment_identity_registry(provider,fingerprint,order_id,followup_id)
    values('manual_qr',encode(sha256(convert_to(new.payment_id,'UTF8')),'hex'),o,new.id);
  return new;
end;
$$;
revoke execute on function artales_economic_private.reserve_followup_payment() from public,anon,authenticated,service_role;
create trigger artales_reserve_followup_payment after insert on artales_economic_private.reconciliation_payment_followups
for each row execute function artales_economic_private.reserve_followup_payment();

create function artales_economic_private.notify_followup_payment()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare u uuid;
begin
  select user_id into strict u from artales_economic_private.reconciliation_offers where id=new.offer_id;
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
  values(u,'care:payment:'||new.id,'transaction',1,'Platba vyřešena','Payment resolved',
    'Potvrdili jsme vaši náhradní platbu. Tím je tento problém s platbou vyřešen. Dříve odečtené nepoužité AT se nevracejí, protože jste doplatili jen použité kredity.',
    'We have confirmed your replacement payment. This payment issue is now resolved. Unused AT previously removed are not restored, as you have only paid for the credits you used.','reconciliation');
  return new;
end;
$$;
revoke execute on function artales_economic_private.notify_followup_payment() from public,anon,authenticated,service_role;
create trigger artales_notify_followup_payment after insert on artales_economic_private.reconciliation_payment_followups
for each row execute function artales_economic_private.notify_followup_payment();

create function public.artales_confirm_reconciliation_payment(
  p_actor_id uuid,p_case_id uuid,p_offer_id uuid,p_review_ref text,p_payment_id text,p_amount_minor integer,p_currency text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype;
  p artales_economic_private.reconciliation_payment_followups%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  code text; v_constraint text;
begin
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Payment follow-up requires READ COMMITTED' using errcode='25000'; end if;
  if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and case_id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','offer_unavailable'); end if;
  perform 1 from public.profiles where id in (p_actor_id,f.user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select * into p from artales_economic_private.reconciliation_payment_followups where case_id=p_case_id;
  if found then
    if p.offer_id is distinct from p_offer_id or p.actor_id is distinct from p_actor_id
      or p.review_ref is distinct from p_review_ref or p.payment_id is distinct from p_payment_id
      or p.amount_minor is distinct from p_amount_minor or p.currency is distinct from p_currency then
      return jsonb_build_object('ok',false,'code','followup_conflict'); end if;
  else
    code:=artales_economic_private.validate_reconciliation_payment(p_actor_id,p_case_id,p_offer_id,p_payment_id,p_amount_minor,p_currency);
    if code<>'eligible' then return jsonb_build_object('ok',false,'code',code); end if;
    select * into strict r from public.artales_economic_correction_resolutions where case_id=p_case_id;
    insert into artales_economic_private.reconciliation_payment_followups(case_id,original_resolution_id,offer_id,actor_id,review_ref,
      payment_id,amount_minor,currency,settled_at_credit)
      values(p_case_id,r.id,p_offer_id,p_actor_id,p_review_ref,p_payment_id,p_amount_minor,p_currency,r.unsettled_at_credit)
      returning * into p;
  end if;
  return jsonb_build_object('ok',true,'code','replacement_confirmed','case_id',p.case_id,'offer_id',p.offer_id,
    'followup_id',p.id,'amount_minor',p.amount_minor,'currency',p.currency,'settled_at_credit',p.settled_at_credit,
    'new_at',0,'external_refund','not_performed');
exception when unique_violation then
  get stacked diagnostics v_constraint=constraint_name;
  if v_constraint='artales_payment_identity_registry_pkey' then return jsonb_build_object('ok',false,'code','payment_identity_conflict'); end if;
  raise;
end;
$$;
revoke execute on function public.artales_confirm_reconciliation_payment(uuid,uuid,uuid,text,text,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.artales_confirm_reconciliation_payment(uuid,uuid,uuid,text,text,integer,text) to service_role;

create or replace function artales_economic_private.reconciliation_offer_display(p_offer_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',f.id,'case_id',f.case_id,'version',f.version,'created_at',f.created_at,
   'issued_at',(f.snapshot->>'issued_at')::bigint,'held_at',(f.snapshot->>'held_at')::bigint,
   'reversed_at',(f.snapshot->>'reversed_at')::bigint,'consumed_at',(f.snapshot->>'consumed_at')::bigint,
   'replacement_minor',(f.snapshot->>'replacement_minor')::bigint,'currency',f.snapshot->>'currency',
   'books',(f.snapshot->>'books')::bigint,'memberships',(f.snapshot->>'memberships')::bigint,'member_books',(f.snapshot->>'member_books')::bigint,
   'choice',ch.choice,'recorded_at',ch.created_at,
   'payment_followup',case when p.id is not null then jsonb_build_object('id',p.id,'amount_minor',p.amount_minor,
     'currency',p.currency,'settled_at_credit',p.settled_at_credit,'recorded_at',p.created_at) end,
   'status',case when artales_economic_private.care_case_economically_closed(f.case_id) then 'closed'
     when artales_economic_private.reconciliation_snapshot(f.case_id,f.actor_id,f.user_id) is distinct from f.snapshot then 'stale'
     when ch.offer_id is not null then 'recorded' else 'awaiting_choice' end)
 from artales_economic_private.reconciliation_offers f left join artales_economic_private.reconciliation_choices ch on ch.offer_id=f.id
 left join artales_economic_private.reconciliation_payment_followups p on p.offer_id=f.id where f.id=p_offer_id
$$;

do $$
begin
  if has_function_privilege('authenticated','public.artales_confirm_reconciliation_payment(uuid,uuid,uuid,text,text,integer,text)','execute')
    or has_function_privilege('anon','public.artales_confirm_reconciliation_payment(uuid,uuid,uuid,text,text,integer,text)','execute')
    or not has_function_privilege('service_role','public.artales_confirm_reconciliation_payment(uuid,uuid,uuid,text,text,integer,text)','execute')
    or has_table_privilege('authenticated','artales_economic_private.reconciliation_payment_followups','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','artales_economic_private.reconciliation_payment_followups','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','artales_economic_private.reconciliation_payment_followups','UPDATE,DELETE,TRUNCATE')
    or has_function_privilege('service_role','artales_economic_private.reserve_followup_payment()','execute') then raise exception 'Unexpected follow-up ACL'; end if;
end;
$$;
