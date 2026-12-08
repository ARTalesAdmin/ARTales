-- C2e.2b isolated candidate: access boundary and pause lifecycle integrity.
-- No live migration, automatic sanction, or financial effect.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,artales_economic_private.membership_pauses,
 artales_economic_private.membership_resumptions in share row exclusive mode;

create function artales_economic_private.membership_case_pending(p_case_id uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog
as $$
 select exists(select 1 from artales_economic_private.membership_pauses mp where mp.case_id=p_case_id
   and not exists(select 1 from artales_economic_private.membership_resumptions mr where mr.pause_id=mp.id))
$$;
revoke execute on function artales_economic_private.membership_case_pending(uuid) from public,anon,authenticated,service_role;
grant execute on function artales_economic_private.membership_case_pending(uuid) to service_role;

-- A single statement, single database timestamp for the public full reader
-- gate and its private media. No need to parse unrelated wallet totals.
-- The server adapter binds p_user_id to the verified session. The service-only
-- RPC also rechecks active profile, role and published work in its snapshot.
create function public.artales_read_effective_reader_access(p_user_id uuid,p_work_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
 with observed as materialized (select clock_timestamp() as at)
 select coalesce((select jsonb_build_object('ok',true,'user_id',p.id,'work_id',w.id,
   'internal_access',p.role::text in ('admin','editor','member'),
   'direct_access',exists(select 1 from public.reader_entitlements e where e.user_id=p.id and e.work_id=w.id
     and e.entitlement_type='online_read' and e.is_active and e.starts_at<=(select at from observed)
     and (e.expires_at is null or e.expires_at>(select at from observed))),
   'library_access',exists(select 1 from artales_economic_private.effective_membership_periods(p.id) m
     where m.starts_at<=(select at from observed) and (m.expires_at is null or m.expires_at>(select at from observed))
       and m.metadata->>'plan'='library'))
 from public.profiles p cross join public.works w where p.id=p_user_id and p.is_active
   and w.id=p_work_id and w.status::text='published'),
 jsonb_build_object('ok',false,'code','access_unavailable'))
$$;
revoke execute on function public.artales_read_effective_reader_access(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_effective_reader_access(uuid,uuid) to service_role;

-- Fence direct trusted-service changes as well as the activation RPC.
-- Existing independent terms remain readable and unchanged. No altered or
-- newly active period may bypass the freeze or overlap a restored period.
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
   where mp.user_id=new.user_id and not exists(select 1 from artales_economic_private.membership_resumptions mr where mr.pause_id=mp.id))
   then raise exception 'New membership requires resolving paused periods' using errcode='23514'; end if;
 if changed and new.is_active and exists(select 1 from artales_economic_private.membership_pauses mp
   join artales_economic_private.membership_resumptions mr on mr.pause_id=mp.id
   where mp.user_id=new.user_id and mp.entitlement_id<>new.id and mr.effective_end>clock_timestamp()
     and (new.expires_at is null or new.expires_at>mr.effective_start) and new.starts_at<mr.effective_end)
   then raise exception 'Membership overlaps a restored period' using errcode='23514'; end if;
 return new;
end;
$$;

create or replace function public.artales_read_customer_care(p_actor_id uuid,p_task_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  select coalesce((select jsonb_build_object('ok',true,'task_id',t.id,'case_id',t.case_id,'reason',c.reason,
    'state',coalesce(e.kind,'contact_required'),'revision',coalesce(e.revision,0),
    'review_due_at',case when response.choice is null and not (artales_economic_private.membership_case_pending(c.id)
      and artales_economic_private.care_case_economically_closed(c.id)) then e.review_due_at end,'customer_choice',response.choice,
    'preferred_locale',case when p.preferred_locale='cs' then 'cs' else 'en' end,
    'draft_locale',e.locale,'draft_template_version',e.template_version,
    'recipient',case when p.is_active then p.email end,
    'draft_recipient_matches',coalesce(p.is_active and artales_economic_private.care_recipient_digest(p.email)=e.recipient_digest,false),
    'events',coalesce((select jsonb_agg(jsonb_build_object('id',h.id,'revision',h.revision,'kind',h.kind,'actor_id',h.actor_id,
       'evidence_ref',h.evidence_ref,'observed_at',h.observed_at,'locale',h.locale,'recorded_at',h.recorded_at,'review_due_at',h.review_due_at)
       order by h.revision desc) from (select * from public.artales_customer_care_events where task_id=t.id order by revision desc limit 100) h),'[]'::jsonb),
    'economic_closed',artales_economic_private.care_case_economically_closed(c.id),
    'membership_pending',artales_economic_private.membership_case_pending(c.id))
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

create or replace function public.artales_list_customer_care_queue(p_actor_id uuid,p_offset integer,p_closed boolean)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with permitted as (select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin'
    and p_offset between 0 and 1000000 and p_closed is not null),
  states as (
    select t.id,t.case_id,t.assigned_to,t.created_at,c.reason,
      coalesce(e.kind,'contact_required') as state,
      case when response.choice is null and not pause.ready_to_restore then e.review_due_at end as review_due_at,
      coalesce(response.choice is null and not pause.ready_to_restore and e.review_due_at<=statement_timestamp(),false) as overdue,
      response.choice as customer_choice,pause.ready_to_restore as membership_ready_to_restore,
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
    cross join lateral (select artales_economic_private.membership_case_pending(c.id)
      and artales_economic_private.care_case_economically_closed(c.id) as ready_to_restore) pause
    where exists(select 1 from permitted)
  ), open_tasks as (select * from states where state<>'review_completed'),
  closed_tasks as (select * from states where state='review_completed'),
  page as (select * from states where (state='review_completed')=p_closed order by membership_ready_to_restore desc,overdue desc,created_at,id limit 40 offset greatest(coalesce(p_offset,0),0))
  select case when exists(select 1 from permitted) then jsonb_build_object('ok',true,
    'open_count',(select count(*)::text from open_tasks),
    'closed_count',(select count(*)::text from closed_tasks),
    'overdue_count',(select count(*)::text from open_tasks where overdue),
    'waiting_count',(select count(*)::text from open_tasks where customer_choice is null and not membership_ready_to_restore and state in ('sent_attested','delivery_attested','review_extended')),
    'membership_restore_count',(select count(*)::text from open_tasks where membership_ready_to_restore),
    'missing_notice_count',(select count(*)::text from open_tasks where not notice_exists),
    'unavailable_contact_count',(select count(*)::text from open_tasks where not contact_available),
    'missing_task_count',(select count(*)::text from public.artales_economic_correction_cases c
      where (c.outcome='internal_corrected' or not artales_economic_private.care_case_economically_closed(c.id)
        or artales_economic_private.membership_case_pending(c.id))
        and not exists(select 1 from public.artales_customer_care_tasks t where t.case_id=c.id)),
    'tasks',coalesce((select jsonb_agg(to_jsonb(page) order by membership_ready_to_restore desc,overdue desc,created_at,id) from page),'[]'::jsonb))
  else jsonb_build_object('ok',false,'code','invalid_actor_or_offset') end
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

do $$
begin
 if has_function_privilege('anon','public.artales_read_effective_reader_access(uuid,uuid)','execute')
  or has_function_privilege('authenticated','public.artales_read_effective_reader_access(uuid,uuid)','execute')
  or not has_function_privilege('service_role','public.artales_read_effective_reader_access(uuid,uuid)','execute')
  or has_function_privilege('service_role','artales_economic_private.guard_membership_overlay_identity()','execute')
  or has_function_privilege('authenticated','artales_economic_private.membership_case_pending(uuid)','execute')
  then raise exception 'Unexpected effective access ACL'; end if;
end;
$$;
