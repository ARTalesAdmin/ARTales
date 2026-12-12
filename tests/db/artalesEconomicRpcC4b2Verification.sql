-- Disposable fixture. No external email and no actual user data.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c4210000-0000-4000-8000-000000000001','reader',true,now(),'ci-cs2@example.invalid','cs'),
 ('c4210000-0000-4000-8000-000000000002','reader',true,now(),'ci-en2@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c4210000-0000-4000-8000-000000000001';
  v uuid:='c4210000-0000-4000-8000-000000000002';
  o uuid; c uuid; t uuid; e uuid; r jsonb; snap jsonb; before_count bigint; conflict_constraint text;
begin
  r:=public.artales_create_manual_qr_order(u,'c4b2-full-correction','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c4b2-original-cs',500,'EUR',a);
  r:=public.artales_open_economic_correction(o,a,'fraud');c:=(r->>'case_id')::uuid;
  select id into t from public.artales_customer_care_tasks where case_id=c;
  if r->>'code' is distinct from 'internal_corrected' or t is null
    or not exists(select 1 from public.artales_inbox_messages where user_id=u and delivery_key='care:review:'||c and subject_en='AT balance update')
    or public.artales_read_customer_care(a,t)->>'economic_closed' is distinct from 'true'
    or public.artales_find_customer_care_task(a,c)->>'task_id' is distinct from t::text then raise exception 'Full correction task/notice missing: %',r; end if;
  select to_jsonb(q) into snap from public.artales_economic_correction_cases q where id=c;
  -- Direct writes cannot bypass canonical transitions, identity or derived fields.
  begin
    insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind,evidence_ref,observed_at)
      values(gen_random_uuid(),t,1,a,'sent_attested','mail-ref-bypass',clock_timestamp());
    raise exception 'Direct send bypass accepted';
  exception when check_violation then
    if sqlerrm<>'Care event rejected: draft_changed' then raise; end if;
  end;
  begin
    insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind,locale,recipient_digest,template_version)
      values(gen_random_uuid(),t,1,a,'prepared','en',repeat('0',64),1);
    raise exception 'Forged locale/digest accepted';
  exception when check_violation then
    if sqlerrm<>'Care event derived evidence mismatch' then raise; end if;
  end;
  begin
    insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind)
      values(gen_random_uuid(),t,1,u,'prepared');
    raise exception 'Nonadmin direct event accepted';
  exception when check_violation then
    if sqlerrm<>'Care event rejected: invalid_actor' then raise; end if;
  end;
  e:=gen_random_uuid();
  r:=public.artales_record_customer_care_event(a,t,e,0,'prepared',null,null);
  if r->>'kind' is distinct from 'prepared' or public.artales_record_customer_care_event(a,t,e,0,'prepared',null,null) is distinct from r
    or public.artales_record_customer_care_event(a,t,e,0,'reply_received','reply-ref-001',clock_timestamp())->>'code' is distinct from 'event_conflict' then raise exception 'Care replay mismatch'; end if;
  -- Exercise the guard's identity-conflict branch independently of race
  -- timing. It must surface the same constraint as a concurrent index
  -- conflict, not a generic check violation. No history may be rewritten.
  begin
    insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind,evidence_ref,observed_at)
      values(e,t,1,a,'reply_received','reply-ref-guard',clock_timestamp());
    raise exception 'Conflicting direct care event accepted';
  exception when unique_violation then
    get stacked diagnostics conflict_constraint=constraint_name;
    if conflict_constraint is distinct from 'artales_customer_care_events_pkey'
      or sqlerrm<>'Care event rejected: event_conflict' then raise; end if;
  end;
  begin
    insert into public.artales_customer_care_events(id,task_id,revision,actor_id,kind,locale,recipient_digest,template_version)
      select id,task_id,revision,actor_id,kind,locale,recipient_digest,template_version
      from public.artales_customer_care_events where id=e;
    raise exception 'Direct exact replay inserted';
  exception when check_violation then
    if sqlerrm<>'Care event rejected: duplicate_event' then raise; end if;
  end;
  if (select count(*) from public.artales_customer_care_events where id=e)<>1
    or public.artales_record_customer_care_event(a,t,e,0,'prepared',null,null) is distinct from r
  then raise exception 'Conflicting direct write altered original event'; end if;
  r:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),1,'review_completed','close-ref-421',clock_timestamp());
  if r->>'kind' is distinct from 'review_completed' or (select to_jsonb(q) from public.artales_economic_correction_cases q where id=c) is distinct from snap then raise exception 'Full internal correction task closure altered case'; end if;
  if not exists(select 1 from jsonb_array_elements(public.artales_list_customer_care_queue(a,0,true)->'tasks') q where q->>'id'=t::text)
    or exists(select 1 from jsonb_array_elements(public.artales_list_customer_care_queue(a,0,false)->'tasks') q where q->>'id'=t::text)
    or public.artales_find_customer_care_task(u,c)->>'ok' is distinct from 'false' then raise exception 'Closed task queue or actor boundary'; end if;
  -- A new historical-looking event is not allowed on the closed revision.
  if public.artales_record_customer_care_event(a,t,gen_random_uuid(),2,'reply_received','reply-ref-421',clock_timestamp())->>'code' is distinct from 'task_closed' then raise exception 'Terminal care task reopened'; end if;
  raise notice 'PASS: full internal correction notice and task, canonical direct-write guard, exact replay, closed history and actor checks';
end;
$$;
reset role;

-- Force failure in notification insertion to prove economic case/task/debit
-- cannot commit independently. Only synthetic CI trigger, removed afterwards.
create function public.ci_fail_care_notice() returns trigger language plpgsql as $$
begin
  if new.user_id='c4210000-0000-4000-8000-000000000002'::uuid and new.delivery_key like 'care:review:%' then
    raise exception 'CI care notice failure' using errcode='23514';
  end if;
  return new;
end;
$$;
create trigger ci_fail_care_notice before insert on public.artales_inbox_messages for each row execute function public.ci_fail_care_notice();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c4210000-0000-4000-8000-000000000002';
  o uuid; r jsonb; n bigint;
begin
  r:=public.artales_create_manual_qr_order(u,'c4b2-rollback','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c4b2-original-rollback',500,'EUR',a);
  select count(*) into n from public.artales_customer_care_tasks;
  begin
    perform public.artales_open_economic_correction(o,a,'fraud');
    raise exception 'Notification error did not propagate';
  exception when check_violation then
    if sqlerrm<>'CI care notice failure' then raise; end if;
  end;
  if exists(select 1 from public.artales_economic_correction_cases where order_id=o)
    or (select count(*) from public.artales_customer_care_tasks)<>n
    or exists(select 1 from public.orders where id=o and metadata?'economic_correction_case_id')
    or public.artales_read_wallet_totals(u)->>'at_credit_balance' is distinct from '5'
    then raise exception 'Partial case/task/financial mutation survived notice failure'; end if;
  raise notice 'PASS: atomic correction, task and Inbox rollback';
end;
$$;
reset role;
drop trigger ci_fail_care_notice on public.artales_inbox_messages;
drop function public.ci_fail_care_notice();

-- Synthetic unlinked review cases deliberately exercise exact queue count
-- and unavailable contact flags across API row limits. No economic effects.
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  before_count bigint; r jsonb;
begin
  before_count:=(public.artales_list_customer_care_queue(a,0,false)->>'open_count')::bigint;
  insert into public.artales_economic_correction_cases(order_id,actor_id,reason,outcome,review_reason)
    select gen_random_uuid(),a,'payment_failure','review_required','ci_unlinked_case' from generate_series(1,1101);
  r:=public.artales_list_customer_care_queue(a,0,false);
  if (r->>'open_count')::bigint<>before_count+1101 or jsonb_array_length(r->'tasks')<>40
    or (r->>'unavailable_contact_count')::bigint<1101 or (r->>'missing_notice_count')::bigint<1101
    or r->>'missing_task_count' is distinct from '0'
    or exists(select 1 from jsonb_array_elements(r->'tasks') q where jsonb_typeof(q->'overdue') is distinct from 'boolean') then
    raise exception 'Incomplete care queue reconciliation: %',r; end if;
  raise notice 'PASS: full care queue counts above API limits, contact blockers and snapshot flags';
end;
$$;
