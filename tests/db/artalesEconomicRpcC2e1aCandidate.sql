-- C2e.1a: immutable reconciliation offer and owned customer decision.
-- Candidate only, no migration, debit, payment, revocation or external mail.
lock table public.profiles in share row exclusive mode;
alter table public.artales_inbox_messages drop constraint artales_inbox_messages_destination_check,
  add constraint artales_inbox_messages_destination_check check(destination in ('library','gallery','credits','membership','reconciliation'));

create table artales_economic_private.reconciliation_offers (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references public.artales_economic_correction_cases(id),
  user_id uuid not null,
  version integer not null check(version>0),
  actor_id uuid not null,
  review_ref text not null check(review_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
  snapshot jsonb not null,
  created_at timestamptz not null default clock_timestamp(),
  unique(case_id,version)
);
create table artales_economic_private.reconciliation_choices (
  offer_id uuid primary key references artales_economic_private.reconciliation_offers(id),
  user_id uuid not null,
  choice text not null check(choice in ('alternative_at','replacement_payment','unwind_review')),
  accepted_snapshot jsonb not null,
  created_at timestamptz not null default clock_timestamp()
);
alter table artales_economic_private.reconciliation_offers enable row level security;
alter table artales_economic_private.reconciliation_choices enable row level security;
revoke all on artales_economic_private.reconciliation_offers,artales_economic_private.reconciliation_choices from public,anon,authenticated,service_role;
grant select,insert on artales_economic_private.reconciliation_offers,artales_economic_private.reconciliation_choices to service_role;
create index artales_reconciliation_recipient_idx on artales_economic_private.reconciliation_offers(user_id,case_id,version desc);

-- Evidence snapshot, never a new wallet. Only proven payment_failure cases,
-- still held or with an already recorded partial remaining reversal.
-- No rounding rule invented: only quote integral captured minor units.
create function artales_economic_private.reconciliation_snapshot(p_case_id uuid,p_actor_id uuid,p_user_id uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare d jsonb; o public.orders%rowtype; i bigint; h bigint; r bigint; used_at bigint; minor numeric;
  a jsonb; allocated bigint; books bigint; memberships bigint; member_books bigint;
begin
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
revoke execute on function artales_economic_private.reconciliation_snapshot(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.reconciliation_snapshot(uuid,uuid,uuid) to service_role;

-- Lock order matches the correction/care RPCs. The private tables are not
-- exposed to customers; actor/recipient is bound by authenticated server guards.
create function artales_economic_private.guard_reconciliation_offer()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare expected jsonb; latest integer; old_snapshot jsonb;
begin
  if current_setting('transaction_isolation')<>'read committed' then raise exception 'Offer requires READ COMMITTED' using errcode='25000'; end if;
  perform 1 from public.profiles where id in (new.actor_id,new.user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=new.user_id and is_active)
    or not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin') then
    raise exception 'Invalid offer actor or recipient' using errcode='23514'; end if;
  expected:=artales_economic_private.reconciliation_snapshot(new.case_id,new.actor_id,new.user_id);
  select version,snapshot into latest,old_snapshot from artales_economic_private.reconciliation_offers where case_id=new.case_id order by version desc limit 1;
  if expected is null or new.snapshot is distinct from expected or new.version<>coalesce(latest,0)+1
    or old_snapshot is not distinct from expected then raise exception 'Offer evidence or version mismatch' using errcode='23514'; end if;
  new.created_at:=clock_timestamp();
  return new;
end;
$$;
revoke execute on function artales_economic_private.guard_reconciliation_offer() from public,anon,authenticated,service_role;
create trigger artales_guard_reconciliation_offer before insert on artales_economic_private.reconciliation_offers
for each row execute function artales_economic_private.guard_reconciliation_offer();

create function public.artales_publish_reconciliation_offer(p_actor_id uuid,p_case_id uuid,p_review_ref text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare u uuid; s jsonb; f artales_economic_private.reconciliation_offers%rowtype; n integer;
begin
  if p_review_ref is null or p_review_ref !~ '^[A-Za-z0-9._:-]{8,100}$' then return jsonb_build_object('ok',false,'code','invalid_reference'); end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor'); end if;
  select o.user_id into u from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id where c.id=p_case_id;
  if u is null then return jsonb_build_object('ok',false,'code','case_unavailable'); end if;
  perform 1 from public.profiles where id in (p_actor_id,u) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')
    or not exists(select 1 from public.profiles where id=u and is_active) then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
  s:=artales_economic_private.reconciliation_snapshot(p_case_id,p_actor_id,u);
  if s is null then return jsonb_build_object('ok',false,'code','review_required'); end if;
  select * into f from artales_economic_private.reconciliation_offers where case_id=p_case_id order by version desc limit 1;
  if found and f.snapshot=s then return jsonb_build_object('ok',true,'offer_id',f.id,'version',f.version); end if;
  n:=coalesce(f.version,0)+1;
  insert into artales_economic_private.reconciliation_offers(case_id,user_id,version,actor_id,review_ref,snapshot)
    values(p_case_id,u,n,p_actor_id,p_review_ref,s) returning * into f;
  return jsonb_build_object('ok',true,'offer_id',f.id,'version',f.version);
end;
$$;

-- Same-transaction Inbox delivery, no email, deadline or financial effect.
-- Persistent pending action lives in the owned reconciliation read model;
-- immutable informational notification is not a permanent action-required flag.
create function artales_economic_private.notify_reconciliation_offer()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,destination)
  values(new.user_id,'care:offer:'||new.id,'information',1,'Nabídka vypořádání platby','Payment reconciliation offer',
    'Připravili jsme možnosti řešení sporné platby. V části Vypořádání najdete konkrétní hodnotu a můžete zaznamenat své rozhodnutí. Výběr sám neodečte AT ani nezmění přístup.',
    'We have prepared options for resolving a payment issue. Open Reconciliation to review the amounts and record your choice. Selecting an option does not itself debit AT or change access.',
    'reconciliation');
  return new;
end;
$$;
revoke execute on function artales_economic_private.notify_reconciliation_offer() from public,anon,authenticated,service_role;
create trigger artales_notify_reconciliation_offer after insert on artales_economic_private.reconciliation_offers
for each row execute function artales_economic_private.notify_reconciliation_offer();

create function artales_economic_private.reconciliation_choice_check(p_user_id uuid,p_offer_id uuid,p_choice text)
returns text language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; w jsonb;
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
    w:=public.artales_read_wallet_totals(p_user_id);
    if (f.snapshot->>'consumed_at')::bigint<=0 or w->>'ok' is distinct from 'true'
      or coalesce((w->>'available_at_credit')::bigint,-1)<(f.snapshot->>'consumed_at')::bigint then return 'insufficient_available_at'; end if;
  elsif p_choice='replacement_payment' and (f.snapshot->>'replacement_minor' is null or (f.snapshot->>'replacement_minor')::bigint<=0) then
    return 'manual_amount_review';
  end if;
  return 'eligible';
end;
$$;
revoke execute on function artales_economic_private.reconciliation_choice_check(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.reconciliation_choice_check(uuid,uuid,text) to service_role;
create function artales_economic_private.guard_reconciliation_choice()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare code text;
begin
  code:=artales_economic_private.reconciliation_choice_check(new.user_id,new.offer_id,new.choice);
  if code<>'eligible' or not exists(select 1 from artales_economic_private.reconciliation_offers f where f.id=new.offer_id and f.user_id=new.user_id and f.snapshot=new.accepted_snapshot) then
    raise exception 'Reconciliation choice rejected: %',code using errcode='23514'; end if;
  new.created_at:=clock_timestamp();
  return new;
end;
$$;
revoke execute on function artales_economic_private.guard_reconciliation_choice() from public,anon,authenticated,service_role;
create trigger artales_guard_reconciliation_choice before insert on artales_economic_private.reconciliation_choices
for each row execute function artales_economic_private.guard_reconciliation_choice();

create function public.artales_choose_reconciliation(p_user_id uuid,p_offer_id uuid,p_choice text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare f artales_economic_private.reconciliation_offers%rowtype; ch artales_economic_private.reconciliation_choices%rowtype; code text;
begin
  perform 1 from public.profiles where id=p_user_id and is_active for update;
  if not found then return jsonb_build_object('ok',false,'code','offer_unavailable'); end if;
  select * into f from artales_economic_private.reconciliation_offers where id=p_offer_id and user_id=p_user_id;
  if not found then return jsonb_build_object('ok',false,'code','offer_unavailable'); end if;
  select * into ch from artales_economic_private.reconciliation_choices where offer_id=f.id;
  if found then
    if ch.choice is distinct from p_choice then return jsonb_build_object('ok',false,'code','choice_conflict'); end if;
  else
    code:=artales_economic_private.reconciliation_choice_check(p_user_id,p_offer_id,p_choice);
    if code<>'eligible' then return jsonb_build_object('ok',false,'code',code); end if;
    insert into artales_economic_private.reconciliation_choices(offer_id,user_id,choice,accepted_snapshot)
      values(f.id,p_user_id,p_choice,f.snapshot) returning * into ch;
  end if;
  return jsonb_build_object('ok',true,'offer_id',f.id,'choice',ch.choice,'recorded_at',ch.created_at,'economic_effect','none');
end;
$$;

-- Safe projection: no private review reference, admin identity, raw bank
-- ID, source allocations or other customer details cross the reader boundary.
create function artales_economic_private.reconciliation_offer_display(p_offer_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select jsonb_build_object('id',f.id,'case_id',f.case_id,'version',f.version,'created_at',f.created_at,
   'issued_at',(f.snapshot->>'issued_at')::bigint,'held_at',(f.snapshot->>'held_at')::bigint,
   'reversed_at',(f.snapshot->>'reversed_at')::bigint,'consumed_at',(f.snapshot->>'consumed_at')::bigint,
   'replacement_minor',(f.snapshot->>'replacement_minor')::bigint,'currency',f.snapshot->>'currency',
   'books',(f.snapshot->>'books')::bigint,'memberships',(f.snapshot->>'memberships')::bigint,'member_books',(f.snapshot->>'member_books')::bigint,
   'choice',ch.choice,'recorded_at',ch.created_at,
   'status',case when artales_economic_private.care_case_economically_closed(f.case_id) then 'closed'
     when artales_economic_private.reconciliation_snapshot(f.case_id,f.actor_id,f.user_id) is distinct from f.snapshot then 'stale'
     when ch.offer_id is not null then 'recorded' else 'awaiting_choice' end)
 from artales_economic_private.reconciliation_offers f left join artales_economic_private.reconciliation_choices ch on ch.offer_id=f.id where f.id=p_offer_id
$$;
revoke execute on function artales_economic_private.reconciliation_offer_display(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.reconciliation_offer_display(uuid) to service_role;

create function public.artales_read_own_reconciliation(p_user_id uuid,p_offset integer)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 with permitted as (select 1 from public.profiles where id=p_user_id and is_active and p_offset between 0 and 1000000),
 latest as (select distinct on(case_id) id,case_id,created_at from artales_economic_private.reconciliation_offers
   where user_id=p_user_id and exists(select 1 from permitted) order by case_id,version desc),
 displayed as (select artales_economic_private.reconciliation_offer_display(id) as item,created_at,id from latest),
 page as (select * from displayed order by created_at desc,id limit 20 offset greatest(coalesce(p_offset,0),0))
 select case when exists(select 1 from permitted) then jsonb_build_object('ok',true,
   'total',(select count(*)::text from displayed),'pending',(select count(*)::text from displayed where item->>'status'='awaiting_choice'),
   'available_at',public.artales_read_wallet_totals(p_user_id)->>'available_at_credit',
   'offers',coalesce((select jsonb_agg(item order by created_at desc,id) from page),'[]'::jsonb))
 else jsonb_build_object('ok',false,'code','invalid_account') end
$$;
create function public.artales_read_admin_reconciliation(p_actor_id uuid,p_case_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 select case when exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')
 then jsonb_build_object('ok',true,'offer',(select artales_economic_private.reconciliation_offer_display(id)
   from artales_economic_private.reconciliation_offers where case_id=p_case_id order by version desc limit 1))
 else jsonb_build_object('ok',false,'code','invalid_actor') end
$$;

create or replace function public.artales_list_customer_care_queue(p_actor_id uuid,p_offset integer,p_closed boolean)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with permitted as (select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin'
    and p_offset between 0 and 1000000 and p_closed is not null),
  states as (
    select t.id,t.case_id,t.assigned_to,t.created_at,c.reason,
      coalesce(e.kind,'contact_required') as state,
      case when response.choice is null then e.review_due_at end as review_due_at,
      coalesce(response.choice is null and e.review_due_at<=statement_timestamp(),false) as overdue,
      response.choice as customer_choice,
      coalesce(e.revision,0) as revision,
      coalesce(p.is_active,false) and nullif(btrim(p.email),'') is not null as contact_available,
      exists(select 1 from public.artales_inbox_messages m where m.user_id=o.user_id and m.delivery_key='care:review:'||c.id) as notice_exists
    from public.artales_customer_care_tasks t join public.artales_economic_correction_cases c on c.id=t.case_id
    left join public.orders o on o.id=c.order_id
    left join public.profiles p on p.id=o.user_id
    left join lateral (select kind,review_due_at,revision from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1) e on true
    left join lateral(select ch.choice from artales_economic_private.reconciliation_offers f
      left join artales_economic_private.reconciliation_choices ch on ch.offer_id=f.id
      where f.case_id=t.case_id order by f.version desc limit 1) response on true
    where exists(select 1 from permitted)
  ), open_tasks as (select * from states where state<>'review_completed'),
  closed_tasks as (select * from states where state='review_completed'),
  page as (select * from states where (state='review_completed')=p_closed order by overdue desc,created_at,id limit 40 offset greatest(coalesce(p_offset,0),0))
  select case when exists(select 1 from permitted) then jsonb_build_object('ok',true,
    'open_count',(select count(*)::text from open_tasks),
    'closed_count',(select count(*)::text from closed_tasks),
    'overdue_count',(select count(*)::text from open_tasks where overdue),
    'waiting_count',(select count(*)::text from open_tasks where customer_choice is null and state in ('sent_attested','delivery_attested','review_extended')),
    'missing_notice_count',(select count(*)::text from open_tasks where not notice_exists),
    'unavailable_contact_count',(select count(*)::text from open_tasks where not contact_available),
    'missing_task_count',(select count(*)::text from public.artales_economic_correction_cases c
      where (c.outcome='internal_corrected' or not artales_economic_private.care_case_economically_closed(c.id))
        and not exists(select 1 from public.artales_customer_care_tasks t where t.case_id=c.id)),
    'tasks',coalesce((select jsonb_agg(to_jsonb(page) order by overdue desc,created_at,id) from page),'[]'::jsonb))
  else jsonb_build_object('ok',false,'code','invalid_actor_or_offset') end
$$;

create or replace function public.artales_read_customer_care(p_actor_id uuid,p_task_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  select coalesce((select jsonb_build_object('ok',true,'task_id',t.id,'case_id',t.case_id,'reason',c.reason,
    'state',coalesce(e.kind,'contact_required'),'revision',coalesce(e.revision,0),
    'review_due_at',case when response.choice is null then e.review_due_at end,'customer_choice',response.choice,
    'preferred_locale',case when p.preferred_locale='cs' then 'cs' else 'en' end,
    'draft_locale',e.locale,'draft_template_version',e.template_version,
    'recipient',case when p.is_active then p.email end,
    'draft_recipient_matches',coalesce(p.is_active and artales_economic_private.care_recipient_digest(p.email)=e.recipient_digest,false),
    'events',coalesce((select jsonb_agg(jsonb_build_object('id',h.id,'revision',h.revision,'kind',h.kind,'actor_id',h.actor_id,
       'evidence_ref',h.evidence_ref,'observed_at',h.observed_at,'locale',h.locale,'recorded_at',h.recorded_at,'review_due_at',h.review_due_at)
       order by h.revision desc) from (select * from public.artales_customer_care_events where task_id=t.id order by revision desc limit 100) h),'[]'::jsonb),
    'economic_closed',artales_economic_private.care_case_economically_closed(c.id))
    from public.artales_customer_care_tasks t join public.artales_economic_correction_cases c on c.id=t.case_id
    left join public.orders o on o.id=c.order_id
    left join public.profiles p on p.id=o.user_id
    left join lateral(select * from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1) e on true
    left join lateral(select ch.choice from artales_economic_private.reconciliation_offers f
      left join artales_economic_private.reconciliation_choices ch on ch.offer_id=f.id
      where f.case_id=t.case_id order by f.version desc limit 1) response on true
    where t.id=p_task_id and exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')),
    jsonb_build_object('ok',false,'code','task_unavailable'))
$$;

do $$
declare f regprocedure;
begin
  foreach f in array array['public.artales_publish_reconciliation_offer(uuid,uuid,text)'::regprocedure,
    'public.artales_choose_reconciliation(uuid,uuid,text)'::regprocedure,'public.artales_read_own_reconciliation(uuid,integer)'::regprocedure,
    'public.artales_read_admin_reconciliation(uuid,uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute') or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected reconciliation RPC ACL'; end if;
  end loop;
  if has_table_privilege('authenticated','artales_economic_private.reconciliation_offers','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','artales_economic_private.reconciliation_choices','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','artales_economic_private.reconciliation_offers','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','artales_economic_private.reconciliation_choices','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','artales_economic_private.reconciliation_offers','UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','artales_economic_private.reconciliation_choices','UPDATE,DELETE,TRUNCATE') then raise exception 'Unexpected reconciliation evidence ACL'; end if;
end;
$$;
