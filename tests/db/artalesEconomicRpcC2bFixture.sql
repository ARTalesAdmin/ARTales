-- Test-only mixed historical member allowance; no fabricated allocation.
insert into public.profiles(id,role,is_active) values
 ('c2300000-0000-4000-8000-000000000001','reader',true),
 ('c2300000-0000-4000-8000-000000000002','reader',true),
 ('c2300000-0000-4000-8000-000000000003','reader',true),
 ('c2300000-0000-4000-8000-000000000004','reader',true);
insert into public.reader_member_unlock_ledger(id,user_id,amount,source)
values('c2310000-0000-4000-8000-000000000001','c2300000-0000-4000-8000-000000000001',2,'promo'),
 ('c2310000-0000-4000-8000-000000000002','c2300000-0000-4000-8000-000000000001',-1,'online_unlock_spend');
insert into public.reader_credit_ledger(user_id,amount,source) values
 ('c2300000-0000-4000-8000-000000000001',8,'promo'),
 ('c2300000-0000-4000-8000-000000000002',5,'promo'),
 ('c2300000-0000-4000-8000-000000000003',5,'promo');
