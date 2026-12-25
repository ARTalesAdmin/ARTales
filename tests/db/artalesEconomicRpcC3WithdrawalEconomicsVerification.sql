-- Disposable C3c test after exact native C3b/C3c migrations and C3 fixtures.
do $$ declare t text;f regprocedure;begin
 foreach t in array array['withdrawal_holds','withdrawal_decisions'] loop
  if not (select relrowsecurity from pg_class where oid=('artales_legal_private.'||t)::regclass)
   or has_table_privilege('anon','artales_legal_private.'||t,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('authenticated','artales_legal_private.'||t,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.'||t,'UPDATE,DELETE,TRUNCATE') then raise exception 'Unexpected economic evidence ACL';end if;
 end loop;
 foreach f in array array['public.artales_read_withdrawal_economics(uuid,uuid)'::regprocedure,'public.artales_reserve_withdrawal_manually(uuid,uuid,boolean)'::regprocedure,'public.artales_decide_withdrawal(uuid,uuid,uuid,integer,text,uuid,uuid,text,text,boolean)'::regprocedure] loop
  if has_function_privilege('anon',f,'EXECUTE') or has_function_privilege('authenticated',f,'EXECUTE') or not has_function_privilege('service_role',f,'EXECUTE') or (select prosecdef from pg_proc where oid=f) then raise exception 'Unexpected economic RPC ACL';end if;
 end loop;
 if exists(select 1 from artales_legal_private.withdrawal_holds) then raise exception 'Historical holds invented';end if;
end $$;
insert into public.profiles(id,role,is_active,profile_completed_at) values ('c3600000-0000-4000-8000-000000000010','reader',true,now());
insert into public.works(id,status) values ('c3600000-0000-4000-8000-000000000001','published'),('c3600000-0000-4000-8000-000000000002','published');
set role service_role;
select public.artales_prepare_qr_contract_review('c3600000-0000-4000-8000-000000000010','c3c-credit','en',public.ci_qr_contract_offer());
do $$
declare u uuid:='c3600000-0000-4000-8000-000000000010'; a uuid:='c1000000-0000-4000-8000-000000000001';
 v uuid:='c3100000-0000-4000-8000-000000000002'; book uuid:='c3600000-0000-4000-8000-000000000001'; child uuid:='c3600000-0000-4000-8000-000000000002';
 n uuid:='c3600000-0000-4000-8000-000000000003'; o uuid; c uuid; h artales_legal_private.withdrawal_holds%rowtype;
 q artales_legal_private.qr_reviews%rowtype; r jsonb; direct jsonb; member jsonb; descendant jsonb; newer uuid; rev int; req uuid; x uuid;
begin
 select * into strict q from artales_legal_private.qr_reviews where user_id=u and request_key='c3c-credit';
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'New confirmation fixture failed %',r;end if;
 o:=(r->>'order_id')::uuid;
 r:=public.artales_fulfill_verified_payment(o,'manual_qr','ci-withdrawal-economic-payment',500,'EUR',a);
 if r->>'code' is distinct from 'fulfilled' then raise exception 'New payment fixture failed %',r;end if;
 -- An obsolete caller must not create a C1 review that fences C3c.
 if public.artales_open_economic_correction(o,a,'customer_withdrawal')->>'code' is distinct from 'withdrawal_case_required'
  or exists(select 1 from public.artales_economic_correction_cases where order_id=o) then raise exception 'Legacy withdrawal diverted';end if;
 set constraints all immediate;set constraints all deferred;
 direct:=public.use_at_credit_online_unlock(u,book);
 if direct->>'code' is distinct from 'credit_unlock_used' then raise exception 'Direct grant fixture failed %',direct;end if;
 member:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
 if member->>'code' is distinct from 'activated' then raise exception 'Member grant fixture failed %',member;end if;
 descendant:=public.use_member_online_unlock(u,child);
 if descendant->>'code' is distinct from 'member_unlock_used' then raise exception 'Member leaf fixture failed %',descendant;end if;
 set constraints all immediate;set constraints all deferred;
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,5,'promo') returning id into newer;
 r:=public.artales_receive_withdrawal(n,u,'Synthetic',o::text,'reader@example.test','en');
 select case_id into strict c from artales_legal_private.withdrawal_case_links where notice_id=n;
 select * into strict h from artales_legal_private.withdrawal_holds where order_id=o;
 if h.issued<>5 or h.quantity<>2 or h.case_id<>c then raise exception 'Wrong FIFO reservation %',h;end if;
 if public.artales_receive_withdrawal(n,u,'Synthetic',o::text,'reader@example.test','en') is distinct from r then raise exception 'Receipt changed';end if;
 r:=public.artales_read_wallet_totals(u);
 if r->>'at_credit_total' is distinct from '7' or r->>'at_credit_balance' is distinct from '5' or r->>'at_credit_held' is distinct from '2' then raise exception 'Incorrect wallet totals %',r;end if;
 if public.artales_gift_reader_credit(u,1,gen_random_uuid())->>'code' is distinct from 'credit_gifted' then raise exception 'Unrelated credit blocked';end if;
 if not exists(select 1 from artales_economic_private.at_allocations aa join public.reader_credit_ledger l on l.id=aa.debit_id where aa.emission_id=newer and l.user_id=u and l.source='contribution') then raise exception 'Allocator did not skip hold';end if;
 if public.artales_gift_reader_credit(u,5,gen_random_uuid())->>'code' is distinct from 'not_enough_credit' then raise exception 'Reserved credit spend possible';end if;
 begin
  insert into public.reader_credit_ledger(user_id,amount,source) values(u,-5,'contribution');
  raise exception 'Direct debit bypass';
 exception when check_violation then null;end;
 begin update public.artales_customer_cases set status='closed' where id=c;raise exception 'Closed active hold';
 exception when raise_exception then if sqlerrm<>'withdrawal_hold_pending' then raise;end if;end;
 if public.artales_open_economic_correction(o,a,'admin_error')->>'code' is distinct from 'withdrawal_case_exists' then raise exception 'Legacy correction did not fence';end if;
 if public.artales_read_withdrawal_economics(a,c)->'rights' is null then raise exception 'No dossier';end if;
 if not exists(select 1 from artales_legal_private.withdrawal_rights(o) where entitlement_id=(member->>'entitlement_id')::uuid and starts_at=(member->>'starts_at')::timestamptz and expires_at=(member->>'expires_at')::timestamptz) then raise exception 'Membership period omitted';end if;
 begin perform public.artales_read_withdrawal_economics(v,c);raise exception 'Nonadmin dossier';
 exception when raise_exception then if sqlerrm<>'admin_required' then raise;end if;end;
 select revision into rev from public.artales_customer_cases where id=c;
 req:=gen_random_uuid();
 x:=public.artales_decide_withdrawal(a,c,req,rev,'revoke',(direct->>'entitlement_id')::uuid,(direct->>'debit_id')::uuid,'at','Verified decision',true);
 if x<>req or exists(select 1 from public.reader_entitlements where id=(direct->>'entitlement_id')::uuid and is_active) then raise exception 'Direct right not revoked';end if;
 -- Commit the revocation before a later repurchase (deferred constraint verifies old state at decision commit).
 set constraints all immediate;set constraints all deferred;
 r:=public.use_at_credit_online_unlock(u,book);
 if r->>'code' is distinct from 'credit_unlock_used' or r->>'debit_id'=direct->>'debit_id' then raise exception 'New purchase failed %',r;end if;
 if public.artales_decide_withdrawal(a,c,req,rev,'revoke',(direct->>'entitlement_id')::uuid,(direct->>'debit_id')::uuid,'at','Verified decision',true)<>req
   or not exists(select 1 from public.reader_entitlements where id=(r->>'entitlement_id')::uuid and is_active) then raise exception 'Replay removed new funding';end if;
 select revision into rev from public.artales_customer_cases where id=c;
 begin perform public.artales_decide_withdrawal(a,c,gen_random_uuid(),rev,'revoke',(direct->>'entitlement_id')::uuid,(direct->>'debit_id')::uuid,'at','Old funding',true);raise exception 'Old debit revoked new grant';
 exception when raise_exception then if sqlerrm<>'right_not_proven' then raise;end if;end;
 perform public.artales_decide_withdrawal(a,c,gen_random_uuid(),rev,'revoke',(member->>'entitlement_id')::uuid,(member->>'debit_id')::uuid,'at','Reviewed membership',true);
 if exists(select 1 from public.reader_entitlements where id=(member->>'entitlement_id')::uuid and is_active)
 or artales_economic_private.member_emission_remaining((member->>'allowance_id')::uuid,u)<>0
 or not exists(select 1 from public.reader_entitlements where id=(descendant->>'entitlement_id')::uuid and is_active) then raise exception 'Member revocation wrong scope';end if;
 select revision into rev from public.artales_customer_cases where id=c;
 perform public.artales_decide_withdrawal(a,c,gen_random_uuid(),rev,'revoke',(descendant->>'entitlement_id')::uuid,(descendant->>'debit_id')::uuid,'member','Reviewed leaf',true);
 if exists(select 1 from public.reader_entitlements where id=(descendant->>'entitlement_id')::uuid and is_active) then raise exception 'Leaf revocation failed';end if;
 select revision into rev from public.artales_customer_cases where id=c;
 req:=gen_random_uuid();
 if public.artales_decide_withdrawal(a,c,req,rev,'reverse',null,null,null,'Reviewed AT reversal',true)<>req
 or public.artales_decide_withdrawal(a,c,req,rev,'reverse',null,null,null,'Reviewed AT reversal',true)<>req then raise exception 'Reversal replay failed';end if;
 if artales_economic_private.emission_remaining(h.emission_id,u)<>0 or public.artales_read_wallet_totals(u)->>'at_credit_balance' is distinct from '3' then raise exception 'Reversal touched unrelated AT';end if;
 if not exists(select 1 from public.orders where id=o and status='fulfilled' and payment_status='paid') then raise exception 'Bank/refund state changed';end if;
 select revision into rev from public.artales_customer_cases where id=c;
 begin perform public.artales_decide_withdrawal(a,c,gen_random_uuid(),rev,'release',null,null,null,'Duplicate decision',true);raise exception 'Duplicate terminal decision';
 exception when raise_exception then if sqlerrm<>'no_active_hold' then raise;end if;end;
end $$;
reset role;
select 'PASS: FIFO, exact reserve, unrelated funds, role and case safeguards, direct and member revocation, repurchase safety, exact reversal and stable replay';
-- Mixed funding must never revoke an unrelated contribution. Also prepare a
-- fresh, independent wallet for actual concurrent PostgREST operations.
insert into public.profiles(id,role,is_active,profile_completed_at) values
 ('c3600000-0000-4000-8000-000000000011','reader',true,now()),
 ('c3600000-0000-4000-8000-000000000012','reader',true,now());
set role service_role;
insert into public.reader_credit_ledger(user_id,amount,source) values('c3600000-0000-4000-8000-000000000011',1,'promo');
select public.artales_prepare_qr_contract_review('c3600000-0000-4000-8000-000000000011','c3c-mixed','en',public.ci_qr_contract_offer());
select public.artales_prepare_qr_contract_review('c3600000-0000-4000-8000-000000000012','c3c-race','en',public.ci_qr_contract_offer());
do $$ declare q artales_legal_private.qr_reviews%rowtype; a uuid:='c1000000-0000-4000-8000-000000000001'; r jsonb; o uuid;begin
 for q in select * from artales_legal_private.qr_reviews where request_key in ('c3c-mixed','c3c-race') loop
  r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
  if r->>'code' is distinct from 'order_confirmed' then raise exception 'Confirmation failed %',r;end if;
  o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','ci-withdrawal-'||q.request_key,500,'EUR',a);
  if r->>'code' is distinct from 'fulfilled' then raise exception 'Payment failed %',r;end if;
 end loop;
end $$;
do $$ declare u uuid:='c3600000-0000-4000-8000-000000000011';a uuid:='c1000000-0000-4000-8000-000000000001';
 n uuid:='c3600000-0000-4000-8000-000000000013';o uuid;c uuid;r jsonb;m jsonb;rev int;req uuid:=gen_random_uuid();begin
 select id into strict o from public.orders where user_id=u and metadata->>'idempotency_key'='c3c-mixed';
 m:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
 if m->>'code' is distinct from 'activated' then raise exception 'Mixed membership failed %',m;end if;
 perform public.artales_receive_withdrawal(n,u,'Synthetic',o::text,'reader@example.test','en');
 select case_id into strict c from artales_legal_private.withdrawal_case_links where notice_id=n;
 r:=public.artales_read_withdrawal_economics(a,c);
 if r->>'reserved_at' is distinct from '4' or r->>'available' is distinct from '0'
  or r->'rights'->0->>'fully_attributable' is distinct from 'false' then raise exception 'Mixed rights/hold wrong %',r;end if;
 select revision into rev from public.artales_customer_cases where id=c;
 begin perform public.artales_decide_withdrawal(a,c,gen_random_uuid(),rev,'revoke',(m->>'entitlement_id')::uuid,(m->>'debit_id')::uuid,'at','Mixed funding',true);raise exception 'Mixed revocation accepted';
 exception when raise_exception then if sqlerrm<>'right_not_proven' then raise;end if;end;
 if public.artales_decide_withdrawal(a,c,req,rev,'release',null,null,null,'Reviewed release',true)<>req
  or public.artales_decide_withdrawal(a,c,req,rev,'release',null,null,null,'Reviewed release',true)<>req then raise exception 'Release not idempotent';end if;
 if public.artales_read_wallet_totals(u)->>'at_credit_balance' is distinct from '4'
  or public.artales_read_wallet_totals(u)->>'at_credit_held' is distinct from '0' then raise exception 'Wrong released balance';end if;
 if public.artales_gift_reader_credit(u,4,gen_random_uuid())->>'code' is distinct from 'credit_gifted' then raise exception 'Released AT unavailable';end if;
 if not exists(select 1 from public.reader_entitlements where id=(m->>'entitlement_id')::uuid and is_active) then raise exception 'Mixed entitlement removed';end if;
end $$;
reset role;
select 'PASS: mixed funding denied, release replay and respend';
insert into public.profiles(id,role,is_active,profile_completed_at) values ('c3600000-0000-4000-8000-000000000016','reader',true,now());
set role service_role;
select public.artales_prepare_qr_contract_review('c3600000-0000-4000-8000-000000000016','c3c-pending','en',public.ci_qr_contract_offer());
do $$ declare u uuid:='c3600000-0000-4000-8000-000000000016';a uuid:='c1000000-0000-4000-8000-000000000001';n uuid:='c3600000-0000-4000-8000-000000000017';q artales_legal_private.qr_reviews%rowtype;r jsonb;o uuid;c uuid;begin
 select * into strict q from artales_legal_private.qr_reviews where user_id=u and request_key='c3c-pending';
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'Pending order fixture failed %',r;end if;
 o:=(r->>'order_id')::uuid;
 perform public.artales_receive_withdrawal(n,u,'Synthetic',o::text,'reader@example.test','en');
 select case_id into strict c from artales_legal_private.withdrawal_case_links where notice_id=n;
 if public.artales_read_withdrawal_economics(a,c)->>'code' is distinct from 'review_only'
  or exists(select 1 from artales_legal_private.withdrawal_holds where order_id=o) then raise exception 'Unpaid order invented a hold';end if;
 if public.artales_open_economic_correction(o,a,'admin_error')->>'code' is distinct from 'withdrawal_case_exists'
  or exists(select 1 from public.artales_economic_correction_cases where order_id=o) then raise exception 'Old correction bypassed open linked notice';end if;
end $$;
reset role;
select 'PASS: pending linked notice stays review only and old correction denied';
-- Existing C1 economic correction evidence must still replay if a notice arrives afterwards.
set role service_role;
do $$ declare u uuid:='c3100000-0000-4000-8000-000000000001';a uuid:='c1000000-0000-4000-8000-000000000001';o uuid;r jsonb;begin
 select id into strict o from public.orders where user_id=u and metadata->>'idempotency_key'='c3-credit';
 r:=public.artales_open_economic_correction(o,a,'admin_error');
 if r->>'code' is distinct from 'internal_corrected' then raise exception 'Missing prior correction %',r;end if;
 perform public.artales_receive_withdrawal('c3600000-0000-4000-8000-000000000018',u,'Synthetic',o::text,'reader@example.test','en');
 if public.artales_open_economic_correction(o,a,'admin_error') is distinct from r
  or exists(select 1 from artales_legal_private.withdrawal_holds where order_id=o) then raise exception 'Prior correction changed or duplicate hold';end if;
end $$;
reset role;
