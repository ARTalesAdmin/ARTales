-- Verify real economic RPC integration and contact lifecycle, without
-- sending anything or modifying the economic case during communication.
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c4200000-0000-4000-8000-000000000001';
  v uuid:='c4200000-0000-4000-8000-000000000002';
  x jsonb; y jsonb; q uuid; o uuid; t uuid; e uuid; at_time timestamptz; due timestamptz;
  baseline jsonb; n bigint;
begin
  x:=public.artales_create_manual_qr_order(u,'c4b-contact-cs','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(x->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c4b-original-cs',500,'EUR',a);
  x:=public.artales_open_economic_correction(o,a,'payment_failure'); q:=(x->>'case_id')::uuid;
  select id into t from public.artales_customer_care_tasks where case_id=q;
  if t is null or not exists(select 1 from public.artales_inbox_messages where user_id=u and delivery_key='care:review:'||q and not action_required)
    then raise exception 'Atomic task/notice missing'; end if;
  if public.artales_open_economic_correction(o,a,'payment_failure') is distinct from x
    or (select count(*) from public.artales_customer_care_tasks where case_id=q)<>1
    or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:review:'||q)<>1 then raise exception 'Duplicate case notification'; end if;
  select to_jsonb(c) into baseline from public.artales_economic_correction_cases c where id=q;
  e:=gen_random_uuid();
  x:=public.artales_record_customer_care_event(a,t,e,0,'prepared',null,null);
  if x->>'kind' is distinct from 'prepared' or public.artales_record_customer_care_event(a,t,e,0,'prepared',null,null) is distinct from x
    or public.artales_read_customer_care(a,t)->>'draft_locale' is distinct from 'cs'
    or public.artales_read_customer_care(a,t)->>'review_due_at' is not null then raise exception 'CZ draft/replay or premature deadline'; end if;
  if public.artales_record_customer_care_event(a,t,gen_random_uuid(),0,'prepared',null,null)->>'code' is distinct from 'stale_task'
    or public.artales_record_customer_care_event(u,t,gen_random_uuid(),1,'prepared',null,null)->>'code' is distinct from 'invalid_actor' then raise exception 'Care authority/revision bypass'; end if;
  -- Locale changes after a draft must not rewrite actual communication.
  update public.profiles set preferred_locale='en' where id=u;
  at_time:=clock_timestamp();
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),1,'sent_attested','mail-ref-001',at_time);
  if x->>'kind' is distinct from 'sent_attested' or public.artales_read_customer_care(a,t)->>'draft_locale' is distinct from 'cs'
    or public.artales_read_customer_care(a,t)->>'review_due_at' is not null then raise exception 'Send evidence changed language or started deadline: %',x; end if;
  at_time:=clock_timestamp();
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),2,'delivery_attested','receipt-ref-001',at_time);
  y:=public.artales_read_customer_care(a,t); due:=(y->>'review_due_at')::timestamptz;
  if x->>'kind' is distinct from 'delivery_attested' or due is distinct from at_time+interval '336 hours' then raise exception 'Review date derivation failed: % %',x,y; end if;
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),3,'review_extended','extension-ref-001',due+interval '24 hours');
  if x->>'kind' is distinct from 'review_extended' then raise exception 'Review extension failed: %',x; end if;
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),4,'reply_received','reply-ref-001',at_time);
  if x->>'kind' is distinct from 'reply_received' or public.artales_read_customer_care(a,t)->>'review_due_at' is not null
    or public.artales_record_customer_care_event(a,t,gen_random_uuid(),5,'review_completed','close-ref-001',clock_timestamp())->>'code' is distinct from 'economic_case_open'
    or (select to_jsonb(c) from public.artales_economic_correction_cases c where id=q) is distinct from baseline
    or artales_economic_private.at_held_total(u)<>5 then raise exception 'Reply changed economic facts or allowed premature closure'; end if;
  perform public.artales_dismiss_economic_correction(q,a,'dismiss-ref-001');
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),5,'review_completed','close-ref-001',clock_timestamp());
  if x->>'kind' is distinct from 'review_completed' then raise exception 'Resolved case not closeable: %',x; end if;
  if public.artales_read_customer_care(u,t)->>'ok' is distinct from 'false' or public.artales_list_customer_care(u,0)->>'ok' is distinct from 'false' then raise exception 'Customer can read private task data'; end if;
  -- English default, changed address invalidates draft, failure clears clock.
  x:=public.artales_create_manual_qr_order(v,'c4b-contact-en','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(x->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c4b-original-en',500,'EUR',a);
  x:=public.artales_open_economic_correction(o,a,'payment_failure');q:=(x->>'case_id')::uuid;
  select id into t from public.artales_customer_care_tasks where case_id=q;
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),0,'prepared',null,null);
  if public.artales_read_customer_care(a,t)->>'draft_locale' is distinct from 'en' then raise exception 'EN draft missing'; end if;
  update public.profiles set email='ci-changed@example.invalid' where id=v;
  if public.artales_record_customer_care_event(a,t,gen_random_uuid(),1,'sent_attested','mail-ref-002',clock_timestamp())->>'code' is distinct from 'draft_changed' then raise exception 'Stale recipient accepted'; end if;
  perform public.artales_record_customer_care_event(a,t,gen_random_uuid(),1,'prepared',null,null);
  perform public.artales_record_customer_care_event(a,t,gen_random_uuid(),2,'sent_attested','mail-ref-003',clock_timestamp());
  perform public.artales_record_customer_care_event(a,t,gen_random_uuid(),3,'delivery_attested','receipt-ref-003',clock_timestamp());
  x:=public.artales_record_customer_care_event(a,t,gen_random_uuid(),4,'contact_failed','bounce-ref-001',clock_timestamp());
  if x->>'kind' is distinct from 'contact_failed' or public.artales_read_customer_care(a,t)->>'review_due_at' is not null then raise exception 'Failed contact retained deadline'; end if;
  select count(*) into n from public.artales_customer_care_tasks t2 where not exists(
    select 1 from public.artales_customer_care_events e2 where e2.task_id=t2.id and e2.kind='review_completed');
  if public.artales_list_customer_care(a,0)->>'open_count' is distinct from n::text then raise exception 'Queue count incomplete'; end if;
  raise notice 'PASS: C4b case/task/notice, localized drafts, immutable send language, delivery/extension/reply/failure, economic boundary and exact queue';
end;
$$;
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub','c4200000-0000-4000-8000-000000000001',false);
do $$
begin
  if not exists(select 1 from public.artales_inbox_messages where delivery_key like 'care:review:%')
    or exists(select 1 from public.artales_inbox_messages where user_id<>'c4200000-0000-4000-8000-000000000001') then raise exception 'Own notice RLS failure'; end if;
  begin
    perform public.artales_list_customer_care('c1000000-0000-4000-8000-000000000001',0);
    raise exception 'Customer RPC exposure';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;
