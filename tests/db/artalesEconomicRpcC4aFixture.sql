-- Test-only auth.uid model, matching existing active own-profile boundary.
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
grant usage on schema auth to anon,authenticated;
grant execute on function auth.uid() to anon,authenticated;
alter table public.profiles add column profile_completed_at timestamptz;
alter table public.profiles enable row level security;
-- Production legacy shape: table-level SELECT for both API roles, narrow UPDATE.
grant select on public.profiles to anon,authenticated;
create policy ci_inbox_own_profile on public.profiles for select to authenticated using(id=(select auth.uid()));
create policy ci_inbox_own_active_update on public.profiles for update to authenticated
using(id=(select auth.uid()) and is_active is true) with check(id=(select auth.uid()) and is_active is true);
insert into public.profiles(id,role,is_active,profile_completed_at) values
 ('c4100000-0000-4000-8000-000000000001','reader',true,now()),
 ('c4100000-0000-4000-8000-000000000002','editor',true,now()),
 ('c4100000-0000-4000-8000-000000000003','admin',true,now()),
 ('c4100000-0000-4000-8000-000000000004','reader',false,now()),
 ('c4100000-0000-4000-8000-000000000005','reader',true,null);

-- Synthetic public catalogue policy with the same profile subquery shape as
-- production tags/work_tags. Keep existing columns usable for anonymous RLS.
create table public.ci_c4a_public_catalogue (id integer primary key,visible boolean not null);
insert into public.ci_c4a_public_catalogue values (1,true),(2,false);
alter table public.ci_c4a_public_catalogue enable row level security;
revoke all on public.ci_c4a_public_catalogue from public,anon,authenticated;
grant select on public.ci_c4a_public_catalogue to anon,authenticated;
create policy ci_c4a_visible_catalogue on public.ci_c4a_public_catalogue for select to anon,authenticated
using(visible or exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active and p.role in ('editor','admin')));
do $$ begin
  if not has_table_privilege('anon','public.profiles','SELECT')
    or not has_table_privilege('authenticated','public.profiles','SELECT')
    or has_table_privilege('authenticated','public.profiles','UPDATE')
    or has_column_privilege('authenticated','public.profiles','role','UPDATE')
    then raise exception 'Fixture does not reproduce production profile ACL'; end if;
end; $$;
