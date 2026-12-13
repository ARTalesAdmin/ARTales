-- ARTales C4a: own-account Inbox and explicit contact channel.
-- One atomic statement, for native CLI 2.122.0; no email or economic effect.
DO $artales_c4a_atomic$
BEGIN
set local lock_timeout = '5s';
lock table public.profiles in share row exclusive mode;
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261213113818')
  or to_regnamespace('artales_economic_private') is null
  or to_regprocedure('public.artales_read_wallet_totals(uuid)') is null
  or not coalesce((select relrowsecurity from pg_class where oid='public.profiles'::regclass),false)
then raise exception 'C4a requires applied C2 and profile RLS'; end if;
-- C4a customer Inbox candidate, disposable PG17 only. Not a migration.
-- No payment, credit, entitlement or mail effect.
lock table public.profiles in share row exclusive mode;
-- Preserve the existing anonymous read scope for legacy policy subqueries,
-- but do not let the historical table-wide SELECT extend to the new column.
-- Production has table SELECT for anon and authenticated; own-profile RLS
-- still prevents anon from seeing any rows. No existing column is removed.
do $profile_contact_acl$
declare legacy_columns text;
begin
  if has_table_privilege('anon','public.profiles','SELECT') then
    select string_agg(format('%I',attname),', ' order by attnum)
      into legacy_columns from pg_attribute
      where attrelid='public.profiles'::regclass and attnum>0 and not attisdropped;
    if legacy_columns is null then raise exception 'Missing legacy profile columns'; end if;
    revoke select on public.profiles from anon;
    execute format('grant select (%s) on public.profiles to anon',legacy_columns);
  end if;
end;
$profile_contact_acl$;
-- NULL = no explicit selection; effective service-contact fallback is email.
alter table public.profiles add column preferred_contact_channel text
  check(preferred_contact_channel in ('email','inbox'));
grant select(preferred_contact_channel),update(preferred_contact_channel) on public.profiles to authenticated;
grant select(preferred_contact_channel) on public.profiles to service_role;
revoke all(preferred_contact_channel) on public.profiles from public,anon;
do $$ begin
  if has_table_privilege('anon','public.profiles','SELECT')
    or has_column_privilege('anon','public.profiles','preferred_contact_channel','SELECT,UPDATE')
    or has_table_privilege('authenticated','public.profiles','UPDATE')
    or has_column_privilege('authenticated','public.profiles','role','UPDATE')
    then raise exception 'Unexpected contact preference privileges'; end if;
end; $$;
create table public.artales_inbox_messages (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  delivery_key text not null check(delivery_key ~ '^[A-Za-z0-9._:-]{1,160}$'),
  category text not null check(category in ('welcome','information','transaction','action_required','support','reward','system')),
  template_version integer not null check(template_version>0),
  subject_cs text not null check(length(btrim(subject_cs)) between 1 and 200),
  subject_en text not null check(length(btrim(subject_en)) between 1 and 200),
  body_cs text not null check(length(btrim(body_cs)) between 1 and 6000),
  body_en text not null check(length(btrim(body_en)) between 1 and 6000),
  action_required boolean not null default false,
  destination text check(destination in ('library','gallery','credits','membership')),
  created_at timestamptz not null default statement_timestamp(),
  available_at timestamptz not null default statement_timestamp(),
  unique(user_id,delivery_key),
  unique(id,user_id),
  check(category<>'action_required' or action_required),
  check(available_at>=created_at)
);
create table public.artales_inbox_read_receipts (
  message_id uuid not null,
  user_id uuid not null,
  read_at timestamptz not null default clock_timestamp(),
  primary key(message_id,user_id),
  foreign key(message_id,user_id) references public.artales_inbox_messages(id,user_id) on delete cascade
);
create index artales_inbox_recipient_order_idx on public.artales_inbox_messages(user_id,created_at desc,id desc);
create index artales_inbox_receipt_recipient_idx on public.artales_inbox_read_receipts(user_id,message_id);
alter table public.artales_inbox_messages enable row level security;
alter table public.artales_inbox_read_receipts enable row level security;
revoke all on public.artales_inbox_messages,public.artales_inbox_read_receipts from public,anon,authenticated,service_role;
grant select on public.artales_inbox_messages,public.artales_inbox_read_receipts to authenticated;
grant select,insert on public.artales_inbox_messages to service_role;
grant select on public.artales_inbox_read_receipts to service_role;
-- A reader may append only their own read receipt, with a server timestamp.
-- This is intentionally not an action resolution, email receipt or consent.
grant insert(message_id,user_id) on public.artales_inbox_read_receipts to authenticated;
create policy artales_inbox_own_visible on public.artales_inbox_messages
for select to authenticated using (
  user_id=(select auth.uid()) and available_at<=statement_timestamp()
  and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active is true)
);
create policy artales_inbox_receipt_own on public.artales_inbox_read_receipts
for select to authenticated using (
  user_id=(select auth.uid()) and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active is true)
);
create policy artales_inbox_receipt_insert_own on public.artales_inbox_read_receipts
for insert to authenticated with check (
  user_id=(select auth.uid()) and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active is true)
  and exists(select 1 from public.artales_inbox_messages m where m.id=message_id and m.user_id=(select auth.uid()))
);

-- Fixed, versioned welcome text; delivery creates NO welcome unlock, AT,
-- entitlement or mail. Only the canonical library/unlock route may grant it.
-- One key per account, not one key per onboarding attempt or template revision.
create function artales_economic_private.deliver_inbox_welcome(p_user_id uuid)
returns void language sql security invoker set search_path=pg_catalog
as $$
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,
    subject_cs,subject_en,body_cs,body_en,destination)
  select p.id,'welcome:v1','welcome',1,
    'Vítejte v ARTales','Welcome to ARTales',
    'Objevujte příběhy v galerii, ukládejte si oblíbená díla a spravujte své přístupy v knihovně. Pokud máte k dispozici uvítací odemčení, najdete ho ve své knihovně. V sekci AT kredity a Členství se dozvíte více o možnostech čtení. Důležité zprávy od ARTales najdete zde.',
    'Explore stories in the gallery, save favourites, and manage your access in your library. If your account has an available welcome unlock, you will find it in your library. Visit AT Credits and Membership to learn about your reading options. Important messages from ARTales will appear here.',
    'library' from public.profiles p where p.id=p_user_id and p.is_active is true and p.profile_completed_at is not null
    on conflict(user_id,delivery_key) do nothing
$$;
revoke execute on function artales_economic_private.deliver_inbox_welcome(uuid) from public,anon,authenticated,service_role;
-- Narrow internal profile trigger. Owner execution is needed because an
-- authenticated account must not have message INSERT authority. No caller
-- arguments, arbitrary text, impersonation, or executable public definer RPC.
create function artales_economic_private.inbox_welcome_after_profile()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
begin
  if new.is_active is true and new.profile_completed_at is not null then
    perform artales_economic_private.deliver_inbox_welcome(new.id);
  end if;
  return new;
end;
$$;
revoke execute on function artales_economic_private.inbox_welcome_after_profile() from public,anon,authenticated,service_role;
create trigger artales_inbox_welcome_after_profile after insert or update of profile_completed_at,is_active on public.profiles
for each row execute function artales_economic_private.inbox_welcome_after_profile();
-- One-time informational backfill for already-completed active accounts.
-- No reconstruction of old messages or welcome eligibility.
do $$ begin
  perform artales_economic_private.deliver_inbox_welcome(p.id)
    from public.profiles p where p.is_active is true and p.profile_completed_at is not null;
end; $$;

-- All reader-facing RPCs are invoker-only and bind identity to auth.uid().
-- No input user ID. RLS is also effective on direct Data API reads.
create function public.artales_inbox_summary()
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  select case when exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active is true)
    then (select jsonb_build_object('ok',true,'unread',count(*) filter(where r.message_id is null)::text)
      from public.artales_inbox_messages m left join public.artales_inbox_read_receipts r
      on r.message_id=m.id and r.user_id=m.user_id where m.user_id=(select auth.uid()))
    else jsonb_build_object('ok',false,'code','invalid_account') end
$$;

create function public.artales_read_inbox(p_before_at timestamptz,p_before_id uuid,p_limit integer)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with permitted as (
    select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active is true
      and p_limit between 1 and 50 and ((p_before_at is null)=(p_before_id is null))
  ), windowed as (
    select m.id,m.category,m.subject_cs,m.subject_en,m.body_cs,m.body_en,m.destination,m.action_required,
      m.created_at,r.read_at
    from public.artales_inbox_messages m left join public.artales_inbox_read_receipts r
      on r.message_id=m.id and r.user_id=m.user_id
    where m.user_id=(select auth.uid()) and exists(select 1 from permitted)
      and (p_before_at is null or (m.created_at,m.id)<(p_before_at,p_before_id))
    order by m.created_at desc,m.id desc limit (least(greatest(coalesce(p_limit,1),1),50)+1)
  ), page as (
    select * from windowed order by created_at desc,id desc limit least(greatest(coalesce(p_limit,1),1),50)
  )
  select case when not exists(select 1 from permitted) then jsonb_build_object('ok',false,'code','invalid_inbox_request')
    else jsonb_build_object('ok',true,'messages',coalesce((select jsonb_agg(to_jsonb(page) order by created_at desc,id desc) from page),'[]'::jsonb),
      'has_more',(select count(*)>p_limit from windowed)) end
$$;

create function public.artales_mark_inbox_read(p_message_id uuid)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_user_id uuid:=(select auth.uid()); v_read_at timestamptz;
begin
  if v_user_id is null or not exists(select 1 from public.profiles p where p.id=v_user_id and p.is_active is true)
    or not exists(select 1 from public.artales_inbox_messages m where m.id=p_message_id and m.user_id=v_user_id) then
    return jsonb_build_object('ok',false,'code','message_unavailable');
  end if;
  insert into public.artales_inbox_read_receipts(message_id,user_id) values(p_message_id,v_user_id)
    on conflict(message_id,user_id) do nothing;
  select read_at into v_read_at from public.artales_inbox_read_receipts r where r.message_id=p_message_id and r.user_id=v_user_id;
  if v_read_at is null then return jsonb_build_object('ok',false,'code','message_unavailable'); end if;
  return jsonb_build_object('ok',true,'message_id',p_message_id,'read_at',v_read_at);
end;
$$;

do $$
declare f regprocedure;
begin
  foreach f in array array['public.artales_inbox_summary()'::regprocedure,
    'public.artales_read_inbox(timestamptz,uuid,integer)'::regprocedure,
    'public.artales_mark_inbox_read(uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to authenticated',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('service_role',f,'execute')
      or not has_function_privilege('authenticated',f,'execute') then raise exception 'Unexpected Inbox RPC grant'; end if;
  end loop;
  if has_table_privilege('anon','public.artales_inbox_messages','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','public.artales_inbox_read_receipts','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.artales_inbox_messages','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.artales_inbox_read_receipts','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_column_privilege('authenticated','public.artales_inbox_read_receipts','read_at','INSERT,UPDATE')
    or has_table_privilege('service_role','public.artales_inbox_messages','UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.artales_inbox_read_receipts','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_function_privilege('authenticated','artales_economic_private.inbox_welcome_after_profile()','execute')
    or has_function_privilege('service_role','artales_economic_private.deliver_inbox_welcome(uuid)','execute')
    then raise exception 'Unexpected Inbox effective privileges'; end if;
end;
$$;
END;
$artales_c4a_atomic$;
