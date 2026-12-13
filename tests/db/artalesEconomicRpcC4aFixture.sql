-- Test-only auth.uid model, matching existing active own-profile boundary.
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;
alter table public.profiles add column profile_completed_at timestamptz;
alter table public.profiles enable row level security;
grant select(id,is_active) on public.profiles to authenticated;
create policy ci_inbox_own_profile on public.profiles for select to authenticated using(id=(select auth.uid()));
create policy ci_inbox_own_active_update on public.profiles for update to authenticated
using(id=(select auth.uid()) and is_active is true) with check(id=(select auth.uid()) and is_active is true);
insert into public.profiles(id,role,is_active,profile_completed_at) values
 ('c4100000-0000-4000-8000-000000000001','reader',true,now()),
 ('c4100000-0000-4000-8000-000000000002','editor',true,now()),
 ('c4100000-0000-4000-8000-000000000003','admin',true,now()),
 ('c4100000-0000-4000-8000-000000000004','reader',false,now()),
 ('c4100000-0000-4000-8000-000000000005','reader',true,null);
