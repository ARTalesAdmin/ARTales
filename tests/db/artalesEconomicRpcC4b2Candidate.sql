-- C4b.2 isolated PG17 candidate. No production migration or external effects.
lock table public.artales_economic_correction_cases,public.artales_customer_care_tasks,
  public.artales_customer_care_events in share row exclusive mode;

-- Direct trusted-service writes must also preserve task identity.
create function artales_economic_private.guard_care_task()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if not exists(select 1 from public.artales_economic_correction_cases c where c.id=new.case_id and c.actor_id=new.assigned_to) then
    raise exception 'Care task must match original case actor' using errcode='23514';
  end if;
  new.created_at:=clock_timestamp();
  return new;
end;
$$;
revoke execute on function artales_economic_private.guard_care_task() from public,anon,authenticated,service_role;
create trigger artales_guard_care_task before insert on public.artales_customer_care_tasks
for each row execute function artales_economic_private.guard_care_task();

create or replace function artales_economic_private.deliver_care_notice(p_case_id uuid)
returns void language sql security invoker set search_path=pg_catalog
as $$
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en)
  select p.id,'care:review:'||c.id,'information',1,
    case when c.outcome='internal_corrected' then 'Změna zůstatku AT' else 'Prověřujeme platbu' end,
    case when c.outcome='internal_corrected' then 'AT balance update' else 'We are checking a payment' end,
    case when c.outcome='internal_corrected' then 'Upravili jsme váš zůstatek AT. Toto oznámení nepotvrzuje vrácení peněz. Pokud budeme potřebovat další informace, ozveme se vám.' else 'Prověřujeme jednu z vašich plateb. Pokud budeme potřebovat vaši pomoc, ozveme se vám. Prosíme, neposílejte citlivé bankovní údaje.' end,
    case when c.outcome='internal_corrected' then 'We have adjusted your AT balance. This notice does not confirm a refund. We will contact you if we need more information.' else 'We are checking one of your payments. We will contact you if we need your help. Please do not send sensitive banking information.' end
  from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id
  join public.profiles p on p.id=o.user_id
  where c.id=p_case_id and p.is_active
  on conflict(user_id,delivery_key) do nothing
$$;

create or replace function artales_economic_private.open_customer_care_task()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  insert into public.artales_customer_care_tasks(case_id,assigned_to) values(new.id,new.actor_id);
  perform artales_economic_private.deliver_care_notice(new.id);
  return new;
end;
$$;

-- Old full internal corrections previously had no task. Backfill task only:
-- do not fabricate historical contact or deliver retrospective notices.
insert into public.artales_customer_care_tasks(case_id,assigned_to)
select c.id,c.actor_id from public.artales_economic_correction_cases c
where c.outcome='internal_corrected' and not exists(select 1 from public.artales_customer_care_tasks t where t.case_id=c.id);

-- A full internal correction is closed economically only with its actual
-- original compensating debit. A partial correction remains open.
create function artales_economic_private.care_case_economically_closed(p_case_id uuid)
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
            or (r.decision='remaining_reversed' and r.unsettled_at_credit=0))))
  )
$$;
revoke execute on function artales_economic_private.care_case_economically_closed(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.care_case_economically_closed(uuid) to service_role;

-- One canonical evaluator, used by both the public invoker RPC and the
-- non-callable table guard. No notice or other write from validation.
create function artales_economic_private.evaluate_customer_care_event(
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
      if not artales_economic_private.care_case_economically_closed(c.id) then
        return jsonb_build_object('ok',false,'code','economic_case_open'); end if;
    end if;
  end if;
  return jsonb_build_object('ok',true,'mode','new','event_id',p_event_id,'revision',v_revision+1,'kind',p_kind,
    'locale',v_locale,'recipient_digest',v_digest,'template_version',v_version,'review_due_at',v_due);
end;
$$;
revoke execute on function artales_economic_private.evaluate_customer_care_event(uuid,uuid,uuid,integer,text,text,timestamptz)
  from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.evaluate_customer_care_event(uuid,uuid,uuid,integer,text,text,timestamptz) to service_role;

create function artales_economic_private.guard_care_event()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v jsonb;
begin
  v:=artales_economic_private.evaluate_customer_care_event(new.actor_id,new.task_id,new.id,new.revision-1,
    new.kind,new.evidence_ref,new.observed_at);
  -- The RPC and this guard evaluate in separate READ COMMITTED statements.
  -- An independent task can commit the same global event ID in between.
  -- In that case the existing identity is a primary-key conflict, whether
  -- observed here or by the unique index at INSERT. Preserve the same
  -- structured RPC outcome; direct table writes must still fail.
  if v->>'ok'='false' and v->>'code'='event_conflict' then
    raise exception 'Care event rejected: event_conflict'
      using errcode='23505',constraint='artales_customer_care_events_pkey',
        schema='public',table='artales_customer_care_events';
  end if;
  if v->>'mode' is distinct from 'new' then
    raise exception 'Care event rejected: %',coalesce(v->>'code','duplicate_event') using errcode='23514';
  end if;
  if new.locale is distinct from v->>'locale' or new.recipient_digest is distinct from v->>'recipient_digest'
    or new.template_version is distinct from (v->>'template_version')::integer
    or new.review_due_at is distinct from (v->>'review_due_at')::timestamptz then
    raise exception 'Care event derived evidence mismatch' using errcode='23514';
  end if;
  new.recorded_at:=clock_timestamp();
  return new;
end;
$$;
revoke execute on function artales_economic_private.guard_care_event() from public,anon,authenticated,service_role;
create trigger artales_guard_care_event before insert on public.artales_customer_care_events
for each row execute function artales_economic_private.guard_care_event();

create function artales_economic_private.care_event_notice()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if new.kind='prepared' then
    perform artales_economic_private.deliver_care_notice(t.case_id) from public.artales_customer_care_tasks t where t.id=new.task_id;
  end if;
  return new;
end;
$$;
revoke execute on function artales_economic_private.care_event_notice() from public,anon,authenticated,service_role;
create trigger artales_care_event_notice after insert on public.artales_customer_care_events
for each row execute function artales_economic_private.care_event_notice();

create or replace function public.artales_record_customer_care_event(
  p_actor_id uuid,p_task_id uuid,p_event_id uuid,p_expected_revision integer,
  p_kind text,p_evidence_ref text,p_observed_at timestamptz
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare v jsonb; e public.artales_customer_care_events%rowtype; v_constraint text;
begin
  v:=artales_economic_private.evaluate_customer_care_event(p_actor_id,p_task_id,p_event_id,p_expected_revision,p_kind,p_evidence_ref,p_observed_at);
  if v->>'ok' is distinct from 'true' then return v; end if;
  if v->>'mode'='replay' then return v-'mode'; end if;
  if v->>'mode' is distinct from 'new' then raise exception 'Invalid care evaluation'; end if;
  insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind,evidence_ref,observed_at,locale,recipient_digest,template_version,review_due_at)
    values(p_event_id,p_task_id,(v->>'revision')::integer,p_actor_id,p_kind,p_evidence_ref,p_observed_at,
      v->>'locale',v->>'recipient_digest',(v->>'template_version')::integer,(v->>'review_due_at')::timestamptz)
    returning * into e;
  return jsonb_build_object('ok',true,'event_id',e.id,'revision',e.revision,'kind',e.kind);
exception when unique_violation then
  get stacked diagnostics v_constraint=constraint_name;
  -- Event ID can race across independent accounts. No retry may silently
  -- attach an ID to another task. A stale revision must be explicitly reloaded.
  if v_constraint='artales_customer_care_events_pkey' then return jsonb_build_object('ok',false,'code','event_conflict'); end if;
  if v_constraint='artales_customer_care_events_task_id_revision_key' then return jsonb_build_object('ok',false,'code','stale_task'); end if;
  raise;
end;
$$;

-- Counts and row overdue flags share the database snapshot; closed work
-- remains accessible. Missing notices on backfilled cases are visible, not
-- guessed to be sent. A missing recipient is a separate manual blocker.
create function public.artales_list_customer_care_queue(p_actor_id uuid,p_offset integer,p_closed boolean)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with permitted as (select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin'
    and p_offset between 0 and 1000000 and p_closed is not null),
  states as (
    select t.id,t.case_id,t.assigned_to,t.created_at,c.reason,
      coalesce(e.kind,'contact_required') as state,e.review_due_at,
      coalesce(e.review_due_at<=statement_timestamp(),false) as overdue,
      coalesce(e.revision,0) as revision,
      coalesce(p.is_active,false) and nullif(btrim(p.email),'') is not null as contact_available,
      exists(select 1 from public.artales_inbox_messages m where m.user_id=o.user_id and m.delivery_key='care:review:'||c.id) as notice_exists
    from public.artales_customer_care_tasks t join public.artales_economic_correction_cases c on c.id=t.case_id
    left join public.orders o on o.id=c.order_id
    left join public.profiles p on p.id=o.user_id
    left join lateral (select kind,review_due_at,revision from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1) e on true
    where exists(select 1 from permitted)
  ), open_tasks as (select * from states where state<>'review_completed'),
  closed_tasks as (select * from states where state='review_completed'),
  page as (select * from states where (state='review_completed')=p_closed order by overdue desc,created_at,id limit 40 offset greatest(coalesce(p_offset,0),0))
  select case when exists(select 1 from permitted) then jsonb_build_object('ok',true,
    'open_count',(select count(*)::text from open_tasks),
    'closed_count',(select count(*)::text from closed_tasks),
    'overdue_count',(select count(*)::text from open_tasks where overdue),
    'waiting_count',(select count(*)::text from open_tasks where state in ('sent_attested','delivery_attested','review_extended')),
    'missing_notice_count',(select count(*)::text from open_tasks where not notice_exists),
    'unavailable_contact_count',(select count(*)::text from open_tasks where not contact_available),
    'missing_task_count',(select count(*)::text from public.artales_economic_correction_cases c
      where (c.outcome='internal_corrected' or not artales_economic_private.care_case_economically_closed(c.id))
        and not exists(select 1 from public.artales_customer_care_tasks t where t.case_id=c.id)),
    'tasks',coalesce((select jsonb_agg(to_jsonb(page) order by overdue desc,created_at,id) from page),'[]'::jsonb))
  else jsonb_build_object('ok',false,'code','invalid_actor_or_offset') end
$$;
create or replace function public.artales_list_customer_care(p_actor_id uuid,p_offset integer)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$ select public.artales_list_customer_care_queue(p_actor_id,p_offset,false) $$;

create or replace function public.artales_read_customer_care(p_actor_id uuid,p_task_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  select coalesce((select jsonb_build_object('ok',true,'task_id',t.id,'case_id',t.case_id,'reason',c.reason,
    'state',coalesce(e.kind,'contact_required'),'revision',coalesce(e.revision,0),'review_due_at',e.review_due_at,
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
    where t.id=p_task_id and exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')),
    jsonb_build_object('ok',false,'code','task_unavailable'))
$$;

create function public.artales_find_customer_care_task(p_actor_id uuid,p_case_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  select case when exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')
    then jsonb_build_object('ok',true,'task_id',(select id from public.artales_customer_care_tasks where case_id=p_case_id))
    else jsonb_build_object('ok',false,'code','invalid_actor') end
$$;
do $$
declare f regprocedure;
begin
  foreach f in array array['public.artales_list_customer_care_queue(uuid,integer,boolean)'::regprocedure,
    'public.artales_find_customer_care_task(uuid,uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute') or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected care queue grant'; end if;
  end loop;
  if has_function_privilege('authenticated','artales_economic_private.evaluate_customer_care_event(uuid,uuid,uuid,integer,text,text,timestamptz)','execute')
    or has_function_privilege('anon','artales_economic_private.evaluate_customer_care_event(uuid,uuid,uuid,integer,text,text,timestamptz)','execute')
    or has_function_privilege('service_role','artales_economic_private.guard_care_event()','execute') then raise exception 'Unexpected care guard ACL'; end if;
end;
$$;
