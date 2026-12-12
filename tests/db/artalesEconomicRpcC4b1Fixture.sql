-- Test-only profile columns already present in the production schema.
alter table public.profiles add column email text;
alter table public.profiles add column preferred_locale text not null default 'en';
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c4200000-0000-4000-8000-000000000001','reader',true,now(),'ci-cs@example.invalid','cs'),
 ('c4200000-0000-4000-8000-000000000002','reader',true,now(),'ci-en@example.invalid','en'),
 ('c4200000-0000-4000-8000-000000000003','reader',true,now(),'ci-other@example.invalid','en');
