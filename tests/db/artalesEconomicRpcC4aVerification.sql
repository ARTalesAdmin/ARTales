-- No production data. Validate onboarding/backfill, account scope, exact
-- aggregate, stable page boundaries, unread idempotence and no economic writes.
do $$
begin
  if (select count(*) from public.artales_inbox_messages where category='welcome')<>3 then
    raise exception 'Welcome backfill missing or duplicates'; end if;
end;
$$;
update public.profiles set profile_completed_at=now() where id='c4100000-0000-4000-8000-000000000005';
update public.profiles set profile_completed_at=now() where id='c4100000-0000-4000-8000-000000000005';
update public.profiles set is_active=true where id='c4100000-0000-4000-8000-000000000004';
update public.profiles set is_active=false where id='c4100000-0000-4000-8000-000000000004';
insert into public.profiles(id,role,is_active,profile_completed_at) values
 ('c4100000-0000-4000-8000-000000000006','member',true,now());
do $$
begin
  if (select count(*) from public.artales_inbox_messages where category='welcome')<>6
    or exists(select 1 from public.artales_inbox_messages group by user_id,delivery_key having count(*)<>1)
    or exists(select 1 from public.reader_credit_ledger where user_id::text like 'c4100000-%')
    or exists(select 1 from public.reader_entitlements where user_id::text like 'c4100000-%')
    or exists(select 1 from public.reader_member_unlock_ledger where user_id::text like 'c4100000-%')
    or exists(select 1 from public.profiles where id::text like 'c4100000-%' and welcome_unlock_claimed_at is not null)
    then raise exception 'Welcome not once-only or created economic effects'; end if;
end;
$$;
set role service_role;
-- Equal timestamps deliberately test deterministic ID tie-break pagination.
insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,created_at,available_at)
select 'c4100000-0000-4000-8000-000000000001','ci-info:'||i,'information',1,'Test','Test','Test','Test','2026-01-01','2026-01-01'
  from generate_series(1,1101) i;
insert into public.artales_inbox_messages(id,user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,action_required)
values('c4110000-0000-4000-8000-000000000001','c4100000-0000-4000-8000-000000000001','ci-action:1','action_required',1,'Test','Test','Test','Test',true);
insert into public.artales_inbox_messages(id,user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en,available_at)
values('c4110000-0000-4000-8000-000000000002','c4100000-0000-4000-8000-000000000001','ci-future:1','information',1,'Test','Test','Test','Test',now()+interval '1 day');
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000001',false);
do $$
declare x jsonb; y jsonb; z jsonb; cur jsonb; v_other uuid; v_seen uuid[]:='{}'; row_id uuid;
begin
  if public.artales_inbox_summary()->>'unread' is distinct from '1103'
    or (select count(*) from public.artales_inbox_messages)<>1103 then raise exception 'Incomplete or cross-account unread aggregate'; end if;
  x:=public.artales_read_inbox(null,null,50);
  while true loop
    if x->>'ok' is distinct from 'true' or jsonb_array_length(x->'messages')>50 then raise exception 'Invalid page'; end if;
    for z in select value from jsonb_array_elements(x->'messages') loop
      row_id:=(z->>'id')::uuid;
      if row_id=any(v_seen) then raise exception 'Repeated message across cursor pages'; end if;
      v_seen:=array_append(v_seen,row_id);
    end loop;
    exit when x->>'has_more'='false';
    cur:=(x->'messages')->(-1);
    x:=public.artales_read_inbox((cur->>'created_at')::timestamptz,(cur->>'id')::uuid,50);
  end loop;
  if cardinality(v_seen)<>1103 then raise exception 'Incomplete cursor traversal: %',cardinality(v_seen); end if;
  if public.artales_read_inbox(null,null,51)->>'ok' is distinct from 'false'
    or public.artales_read_inbox(now(),null,20)->>'ok' is distinct from 'false' then raise exception 'Invalid page accepted'; end if;
  x:=public.artales_mark_inbox_read('c4110000-0000-4000-8000-000000000001');
  y:=public.artales_mark_inbox_read('c4110000-0000-4000-8000-000000000001');
  if x->>'ok' is distinct from 'true' or x is distinct from y or public.artales_inbox_summary()->>'unread' is distinct from '1102'
    or not exists(select 1 from public.artales_inbox_messages where id='c4110000-0000-4000-8000-000000000001' and action_required)
    then raise exception 'Read replay, unread total or action-required independence failed: % %',x,y; end if;
  if public.artales_mark_inbox_read('c4110000-0000-4000-8000-000000000002')->>'code' is distinct from 'message_unavailable'
    then raise exception 'Future message read accepted'; end if;
  begin
    insert into public.artales_inbox_read_receipts(message_id,user_id,read_at)
      values('c4110000-0000-4000-8000-000000000001','c4100000-0000-4000-8000-000000000001','2000-01-01');
    raise exception 'Client can forge receipt time';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.artales_inbox_read_receipts(message_id,user_id)
      values('c4110000-0000-4000-8000-000000000001','c4100000-0000-4000-8000-000000000002');
    raise exception 'Client can mark another account read';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS: full unread count, cursor pagination, read replay, independent action flag and write ACL';
end;
$$;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000002',false);
do $$
begin
  if public.artales_inbox_summary()->>'unread' is distinct from '1' or (select count(*) from public.artales_inbox_messages)<>1
    or public.artales_mark_inbox_read('c4110000-0000-4000-8000-000000000001')->>'code' is distinct from 'message_unavailable'
    or exists(select 1 from public.artales_inbox_read_receipts) then raise exception 'Editor crossed customer boundary'; end if;
end;
$$;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000003',false);
do $$
begin
  if public.artales_inbox_summary()->>'unread' is distinct from '1' or (select count(*) from public.artales_inbox_messages)<>1 then
    raise exception 'Admin does not have same own-account Inbox'; end if;
end;
$$;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000004',false);
do $$
begin
  if public.artales_inbox_summary()->>'code' is distinct from 'invalid_account'
    or public.artales_read_inbox(null,null,20)->>'ok' is distinct from 'false'
    or exists(select 1 from public.artales_inbox_messages) then raise exception 'Inactive profile crossed Inbox boundary'; end if;
end;
$$;
reset role;
set role anon;
do $$
begin
  begin
    perform public.artales_inbox_summary();
    raise exception 'Anon accessed Inbox';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;
do $$ begin raise notice 'PASS: Inbox role separation, active-profile boundary, once-only welcome, no economic effects'; end; $$;

set role authenticated;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000001',false);
do $$
begin
  if (select preferred_contact_channel from public.profiles where id=(select auth.uid())) is not null then raise exception 'Fabricated confirmation'; end if;
  update public.profiles set preferred_contact_channel='inbox' where id=(select auth.uid()) and preferred_contact_channel is null;
  if not found or (select preferred_contact_channel from public.profiles where id=(select auth.uid())) is distinct from 'inbox' then raise exception 'Confirmation failed'; end if;
  update public.profiles set preferred_contact_channel='email' where id=(select auth.uid()) and preferred_contact_channel is null;
  if found then raise exception 'Stale panel overwrote choice'; end if;
  update public.profiles set preferred_contact_channel='email' where id=(select auth.uid());
  if (select preferred_contact_channel from public.profiles where id=(select auth.uid())) is distinct from 'email' then raise exception 'Settings change failed'; end if;
  update public.profiles set preferred_contact_channel='inbox' where id='c4100000-0000-4000-8000-000000000002';
  if found then raise exception 'Cross-account preference write'; end if;
  begin
    update public.profiles set preferred_contact_channel='sms' where id=(select auth.uid());
    raise exception 'Invalid channel accepted';
  exception when check_violation then null;
  end;
  begin
    update public.profiles set role='admin' where id=(select auth.uid());
    raise exception 'Role escalation';
  exception when insufficient_privilege then null;
  end;
end; $$;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000002',false);
do $$ begin
  if (select preferred_contact_channel from public.profiles where id=(select auth.uid())) is not null then raise exception 'Other account changed'; end if;
end; $$;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000004',false);
do $$ begin
  update public.profiles set preferred_contact_channel='inbox' where id=(select auth.uid());
  if found then raise exception 'Inactive profile changed preference'; end if;
end; $$;
reset role;
set role anon;
do $$ begin
  if has_table_privilege('anon','public.profiles','SELECT')
    or has_column_privilege('anon','public.profiles','preferred_contact_channel','SELECT,UPDATE')
    or not has_column_privilege('anon','public.profiles','id','SELECT')
    or not has_column_privilege('anon','public.profiles','role','SELECT')
    or not has_column_privilege('anon','public.profiles','is_active','SELECT')
    then raise exception 'Legacy profile ACL transition incorrect'; end if;
  if (select count(id) from public.profiles)<>0 then raise exception 'Anonymous profile row exposed'; end if;
  if (select count(*) from public.ci_c4a_public_catalogue)<>1 then raise exception 'Public catalogue policy regressed'; end if;
  begin
    perform preferred_contact_channel from public.profiles;
    raise exception 'Anon preference access';
  exception when insufficient_privilege then null;
  end;
end; $$;
reset role;
do $$ begin raise notice 'PASS: explicit preference, stale-panel guard, production-shaped ACL, anonymous catalogue preserved'; end; $$;
