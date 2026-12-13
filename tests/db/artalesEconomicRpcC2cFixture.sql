-- Production-shaped request table in the disposable fixture only.
create table public.reader_entitlement_requests (
  id uuid primary key default gen_random_uuid(),
  requested_by_user_id uuid not null references public.profiles(id) on delete cascade,
  target_user_id uuid not null references public.profiles(id) on delete cascade,
  work_id uuid not null references public.works(id) on delete cascade,
  request_type text not null default 'online_read_manual_grant' check(request_type='online_read_manual_grant'),
  status text not null default 'pending' check(status in ('pending','approved','rejected','cancelled')),
  note text,admin_note text,reviewed_by_user_id uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
alter table public.reader_entitlement_requests enable row level security;
grant all on public.reader_entitlement_requests,public.reader_entitlements to service_role,anon,authenticated;
insert into public.profiles(id,role,is_active) values
 ('c2400000-0000-4000-8000-000000000001','editor',true),
 ('c2400000-0000-4000-8000-000000000002','reader',true),
 ('c2400000-0000-4000-8000-000000000003','reader',true),
 ('c2400000-0000-4000-8000-000000000004','reader',true),
 ('c2400000-0000-4000-8000-000000000005','reader',true),
 ('c2400000-0000-4000-8000-000000000006','reader',false),
 ('c2400000-0000-4000-8000-000000000007','reader',true);
insert into public.reader_entitlement_requests(requested_by_user_id,target_user_id,work_id,status,reviewed_by_user_id)
values('c2400000-0000-4000-8000-000000000001','c2400000-0000-4000-8000-000000000002',
 '22222222-2222-4222-8222-222222222222','approved','c1000000-0000-4000-8000-000000000001');
-- Large synthetic histories cross the usual API row limits; non-AT credits
-- deliberately exist and must not enter the balance.
insert into public.reader_credit_ledger(user_id,amount,source)
select 'c2400000-0000-4000-8000-000000000005',1,'promo' from generate_series(1,1101);
insert into public.reader_credit_ledger(user_id,credit_type,amount,source)
values('c2400000-0000-4000-8000-000000000005','other_credit',999,'promo');
insert into public.reader_member_unlock_ledger(user_id,amount,source)
select 'c2400000-0000-4000-8000-000000000005',1,'promo' from generate_series(1,1102);
-- C1 is already installed. Exercise its real support checkout/fulfillment
-- rather than creating fake paid rows through a stale direct writer.
set role service_role;
do $$
declare r jsonb; o uuid; n integer;
begin
  for n in 1..201 loop
    r:=public.artales_create_manual_qr_order('c2400000-0000-4000-8000-000000000005',
      'c2c-support-'||n,'support','support_5','CZ','cz_domestic_qr','CZK',12500,500,null,'Synthetic');
    if r->>'code' is distinct from 'order_created' then raise exception 'C2c support checkout failed: %',r; end if;
    o:=(r->>'order_id')::uuid;
    r:=public.artales_fulfill_verified_payment(o,'manual_qr','c2c-support-proof-'||n,12500,'CZK',
      'c1000000-0000-4000-8000-000000000001');
    if r->>'code' is distinct from 'fulfilled' or r->>'emission_id' is not null then
      raise exception 'C2c support fulfillment failed: %',r;
    end if;
  end loop;
end;
$$;
reset role;
insert into public.reader_credit_ledger(user_id,amount,source) values
 ('c2400000-0000-4000-8000-000000000002',5,'promo'),
 ('c2400000-0000-4000-8000-000000000003',5,'promo'),
 ('c2400000-0000-4000-8000-000000000004',5,'promo'),
 ('c2400000-0000-4000-8000-000000000007',5,'promo');
-- Valid existing future and expired grants. No new paid evidence inferred.
insert into public.reader_entitlements(user_id,work_id,entitlement_type,source,starts_at,expires_at)
values('c2400000-0000-4000-8000-000000000003','22222222-2222-4222-8222-222222222222','online_read','promo',now()+interval '1 day',null),
 ('c2400000-0000-4000-8000-000000000004','22222222-2222-4222-8222-222222222222','online_read','promo',now()-interval '2 days',now()-interval '1 day');
