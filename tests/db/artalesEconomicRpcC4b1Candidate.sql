-- C4b.1 isolated PG17 candidate. No production migration or email sending.
-- One durable administrative task per case; communication evidence is append-only.
lock table public.artales_economic_correction_cases,public.artales_economic_correction_resolutions in share row exclusive mode;
create table public.artales_customer_care_tasks (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null unique references public.artales_economic_correction_cases(id),
  assigned_to uuid not null,
  created_at timestamptz not null default clock_timestamp()
);
create table public.artales_customer_care_events (
  id uuid primary key,
  task_id uuid not null references public.artales_customer_care_tasks(id),
  revision integer not null check(revision>0),
  actor_id uuid not null,
  kind text not null check(kind in ('prepared','sent_attested','delivery_attested','contact_failed','reply_received','review_extended','review_completed')),
  evidence_ref text check(evidence_ref ~ '^[A-Za-z0-9._:-]{8,100}$'),
  observed_at timestamptz,
  locale text check(locale in ('cs','en')),
  recipient_digest text check(recipient_digest ~ '^[0-9a-f]{64}$'),
  template_version integer check(template_version=1),
  review_due_at timestamptz,
  recorded_at timestamptz not null default clock_timestamp(),
  unique(task_id,revision),
  check((locale is null)=(recipient_digest is null) and (locale is null)=(template_version is null))
);
alter table public.artales_customer_care_tasks enable row level security;
alter table public.artales_customer_care_events enable row level security;
revoke all on public.artales_customer_care_tasks,public.artales_customer_care_events from public,anon,authenticated,service_role;
grant select,insert on public.artales_customer_care_tasks,public.artales_customer_care_events to service_role;
-- Current contact address is read only from the actual profile. No copy of
-- the raw address in persistent task/event records; a digest binds a draft.
create function artales_economic_private.care_recipient_digest(p_email text)
returns text language sql immutable security invoker set search_path=pg_catalog
as $$ select case when nullif(btrim(p_email),'') is not null then encode(sha256(convert_to(btrim(p_email),'UTF8')),'hex') end $$;
revoke execute on function artales_economic_private.care_recipient_digest(text) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.care_recipient_digest(text) to service_role;

-- Neutral, versioned localized notification. No unsupported assertion of
-- refund, fraud, payment reversal, debt, benefit change or legal deadline.
create function artales_economic_private.deliver_care_notice(p_case_id uuid)
returns void language sql security invoker set search_path=pg_catalog
as $$
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en)
  select p.id,'care:review:'||c.id,'information',1,
    'Posouzení platby','Payment review',
    'Posuzujeme platbu související s vaším účtem ARTales. Pokud budeme potřebovat vaše rozhodnutí nebo další informace, ozveme se vám. Založení tohoto případu neznamená potvrzení vrácení peněz ani odnětí přístupu. Prosíme, neposílejte citlivé bankovní údaje.',
    'We are reviewing a payment related to your ARTales account. If we need a decision or more information from you, we will contact you. Opening this review does not confirm a refund or withdrawal of access. Please do not send sensitive banking information.'
  from public.artales_economic_correction_cases c join public.orders o on o.id=c.order_id
  join public.profiles p on p.id=o.user_id
  where c.id=p_case_id and c.outcome='review_required' and p.is_active
  on conflict(user_id,delivery_key) do nothing
$$;
revoke execute on function artales_economic_private.deliver_care_notice(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.deliver_care_notice(uuid) to service_role;

create function artales_economic_private.open_customer_care_task()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if new.outcome='review_required' then
    insert into public.artales_customer_care_tasks(case_id,assigned_to) values(new.id,new.actor_id);
    perform artales_economic_private.deliver_care_notice(new.id);
  end if;
  return new;
end;
$$;
revoke execute on function artales_economic_private.open_customer_care_task() from public,anon,authenticated,service_role;
create trigger artales_open_customer_care_task after insert on public.artales_economic_correction_cases
for each row execute function artales_economic_private.open_customer_care_task();

-- Existing unresolved cases get a task, NOT a retrospective notice or
-- fake contact evidence. Explicit preparation can publish a missing notice.
insert into public.artales_customer_care_tasks(case_id,assigned_to)
select c.id,c.actor_id from public.artales_economic_correction_cases c
left join public.artales_economic_correction_resolutions r on r.case_id=c.id
where c.outcome='review_required' and (r.id is null or coalesce(r.unsettled_at_credit,0)>0);

-- App-facing event write: no effects on orders, credits, access or delivery.
-- Under the shared account lock, verify exact previous revision and replay.
-- p_observed_at is an operator's attestation, not provider proof.
create function public.artales_record_customer_care_event(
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
    return jsonb_build_object('ok',true,'event_id',e.id,'revision',e.revision,'kind',e.kind);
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
    perform artales_economic_private.deliver_care_notice(c.id);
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
      if not exists(select 1 from public.artales_economic_correction_resolutions r where r.case_id=c.id
        and (r.decision in ('dismissed_after_review','replacement_verified')
          or (r.decision='remaining_reversed' and r.unsettled_at_credit=0))) then
        return jsonb_build_object('ok',false,'code','economic_case_open'); end if;
    end if;
  end if;
  insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind,evidence_ref,observed_at,locale,recipient_digest,template_version,review_due_at)
    values(p_event_id,t.id,v_revision+1,p_actor_id,p_kind,p_evidence_ref,p_observed_at,v_locale,v_digest,v_version,v_due)
    returning * into e;
  return jsonb_build_object('ok',true,'event_id',e.id,'revision',e.revision,'kind',e.kind);
end;
$$;

-- Admin-only queue and exact counts; each result uses one SQL snapshot.
-- No raw email or evidence references in the queue. Limit is a UI page only.
create function public.artales_list_customer_care(p_actor_id uuid,p_offset integer)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with permitted as (select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin' and p_offset between 0 and 1000000),
  states as (
    select t.id,t.case_id,t.assigned_to,t.created_at,c.reason,
      coalesce(e.kind,'contact_required') as state,e.review_due_at,
      coalesce(e.revision,0) as revision
    from public.artales_customer_care_tasks t join public.artales_economic_correction_cases c on c.id=t.case_id
    left join lateral (select kind,review_due_at,revision from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1) e on true
    where exists(select 1 from permitted)
  ), open_tasks as (select * from states where state<>'review_completed'),
  page as (select * from open_tasks order by (review_due_at<=statement_timestamp()) desc nulls last,created_at,id limit 40 offset greatest(coalesce(p_offset,0),0))
  select case when exists(select 1 from permitted) then jsonb_build_object('ok',true,
    'open_count',(select count(*)::text from open_tasks),
    'overdue_count',(select count(*)::text from open_tasks where review_due_at<=statement_timestamp()),
    'waiting_count',(select count(*)::text from open_tasks where state in ('sent_attested','delivery_attested','review_extended')),
    'tasks',coalesce((select jsonb_agg(to_jsonb(page) order by (review_due_at<=statement_timestamp()) desc nulls last,created_at,id) from page),'[]'::jsonb))
  else jsonb_build_object('ok',false,'code','invalid_actor_or_offset') end
$$;

create function public.artales_read_customer_care(p_actor_id uuid,p_task_id uuid)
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
    'economic_closed',coalesce(r.decision in ('dismissed_after_review','replacement_verified') or
       (r.decision='remaining_reversed' and r.unsettled_at_credit=0),false))
    from public.artales_customer_care_tasks t join public.artales_economic_correction_cases c on c.id=t.case_id
    left join public.orders o on o.id=c.order_id
    left join public.profiles p on p.id=o.user_id
    left join public.artales_economic_correction_resolutions r on r.case_id=c.id
    left join lateral(select * from public.artales_customer_care_events where task_id=t.id order by revision desc limit 1) e on true
    where t.id=p_task_id and exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin')),
    jsonb_build_object('ok',false,'code','task_unavailable'))
$$;
do $$
declare f regprocedure;
begin
  foreach f in array array['public.artales_record_customer_care_event(uuid,uuid,uuid,integer,text,text,timestamptz)'::regprocedure,
    'public.artales_list_customer_care(uuid,integer)'::regprocedure,'public.artales_read_customer_care(uuid,uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute') or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected care RPC ACL'; end if;
  end loop;
  if has_table_privilege('anon','public.artales_customer_care_tasks','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.artales_customer_care_tasks','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','public.artales_customer_care_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.artales_customer_care_events','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.artales_customer_care_tasks','UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.artales_customer_care_events','UPDATE,DELETE,TRUNCATE')
    then raise exception 'Unexpected care table privileges'; end if;
end;
$$;
