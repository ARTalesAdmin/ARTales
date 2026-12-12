-- Isolated synthetic tests. Never run on production.
-- A four-AT synthetic tier lets a single membership use three sources.
insert into public.membership_plans(code,name,intro_price_eur,monthly_online_unlocks,monthly_at_credits,unlimited_online_reading,is_active)
 values('plus','CI synthetic plus',4,2,0,false,true)
 on conflict(code) do update set intro_price_eur=4,monthly_online_unlocks=2,monthly_at_credits=0,unlimited_online_reading=false,is_active=true;
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5800000-0000-4000-8000-000000000001','reader',true,now(),'ci-mixed-three@example.invalid','cs'),
 ('c5800000-0000-4000-8000-000000000002','reader',true,now(),'ci-mixed-zero@example.invalid','en'),
 ('c5800000-0000-4000-8000-000000000003','reader',true,now(),'ci-mixed-elapsed@example.invalid','cs'),
 ('c5800000-0000-4000-8000-000000000004','reader',true,now(),'ci-mixed-unknown@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid; o uuid;c uuid;f uuid;r jsonb;d jsonb;v integer;
begin
 for u in select id from public.profiles where id in('c5800000-0000-4000-8000-000000000001','c5800000-0000-4000-8000-000000000002','c5800000-0000-4000-8000-000000000004') order by id loop
   if u='c5800000-0000-4000-8000-000000000004'::uuid then
     insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'admin_adjustment');
   else
     insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo');
   end if;
   if u='c5800000-0000-4000-8000-000000000001'::uuid then
     insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'bonus');
   end if;
   r:=public.artales_create_manual_qr_order(u,'c2e3c2-order-'||u,'credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
   perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3c2-payment-'||u,500,'EUR',a);
   if u='c5800000-0000-4000-8000-000000000001'::uuid then
     r:=public.activate_reader_membership_with_credits(u,'plus',4,2,0,false,gen_random_uuid());
     if r->>'code' is distinct from 'activated' then raise exception 'Three source membership: %',r; end if;
     r:=public.use_member_online_unlock(u,'22222222-2222-4222-8222-222222222222');
     if r->>'code' is distinct from 'member_unlock_used' then raise exception 'Three source child book: %',r; end if;
   else
     v:=case when u='c5800000-0000-4000-8000-000000000002'::uuid then 3 else 1 end;
     for j in 1..v loop
       r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
       if r->>'code' is distinct from 'activated' then raise exception 'Zero or unknown source fixture: %',r; end if;
     end loop;
   end if;
   r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
   if u='c5800000-0000-4000-8000-000000000001'::uuid then
     r:=public.artales_settle_economic_correction(c,a,'remaining_reversed','review-prior-reverse-580',null,null,null);
     if r->>'code' is distinct from 'remaining_reversed' or r->>'reversed_at_credit' is distinct from '3' then raise exception 'Partial reversal fixture: %',r; end if;
   end if;
   r:=public.artales_publish_reconciliation_offer(a,c,'review-boundary-offer-580');f:=(r->>'offer_id')::uuid;
   if f is null then raise exception 'Boundary offer unavailable: %',r; end if;
   d:=public.artales_read_admin_reconciliation(a,c)->'offer';
   if u='c5800000-0000-4000-8000-000000000004'::uuid then
     if d->>'membership_return_at' is not null or d->>'membership_unwind_eligible' is distinct from 'false' then raise exception 'Unknown source quoted as refundable: %',d; end if;
   else
     if d->>'membership_unwind_eligible' is distinct from 'true'
       or (d->>'membership_return_at')::int<>(case when u='c5800000-0000-4000-8000-000000000001'::uuid then 2 else 1 end)
       or d->>'held_at' is distinct from '0' then raise exception 'Boundary quote invalid: %',d; end if;
   end if;
   if public.artales_choose_reconciliation(u,f,'unwind_review')->>'choice' is distinct from 'unwind_review' then raise exception 'Boundary consent missing'; end if;
 end loop;
end;
$$;
-- Create a historical synthetic grant with matching immutable debit and
-- allowance terms. No trigger disabling, time rewrites or production data.
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5800000-0000-4000-8000-000000000003';
 o uuid;c uuid;f uuid;d uuid:=gen_random_uuid();e uuid:=gen_random_uuid();m uuid:=gen_random_uuid();
 s timestamptz:=clock_timestamp()-interval '31 days';t timestamptz:=s+interval '30 days';r jsonb;
begin
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo');
 r:=public.artales_create_manual_qr_order(u,'c2e3c2-expired','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3c2-expired',500,'EUR',a);
 insert into public.reader_credit_ledger(id,user_id,amount,source,metadata) values(d,u,-2,'credit_spend',
   jsonb_build_object('kind','membership_activation','plan','basic','starts_at',s,'expires_at',t,
     'economic_benefit_v1',jsonb_build_object('entitlement_id',e,'allowance_id',m),
     'economic_request',jsonb_build_object('member_unlocks',2,'price_at',2,'tier','basic')));
 insert into public.reader_member_unlock_ledger(id,user_id,amount,source,metadata) values(m,u,2,'membership_activation',
   jsonb_build_object('kind','membership_unlock_allowance','economic_funding_v1',jsonb_build_object('ledger','at','debit_id',d),
     'plan','basic','starts_at',s,'expires_at',t));
 insert into public.reader_entitlements(id,user_id,entitlement_type,source,starts_at,expires_at,metadata) values(e,u,'membership_access','subscription_monthly',s,t,
   jsonb_build_object('plan','basic','price_at',2,'member_unlocks',2,'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',d)));
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-expired-mixed-580');f:=(r->>'offer_id')::uuid;
 r:=public.artales_read_admin_reconciliation(a,c)->'offer';
 if f is null or r->>'membership_unwind_eligible' is distinct from 'false' or r->>'membership_return_at' is not null
   or public.artales_choose_reconciliation(u,f,'unwind_review')->>'choice' is distinct from 'unwind_review' then
   raise exception 'Expired mixed member must be review-only: %',r; end if;
end;
$$;
-- Funded benefit constraints completed on earlier transaction boundary.
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid;c uuid;f uuid;mu uuid;r jsonb;w jsonb;old_resolution uuid;expected integer;before_grants jsonb;
begin
 for u in select id from public.profiles where id in('c5800000-0000-4000-8000-000000000001','c5800000-0000-4000-8000-000000000002','c5800000-0000-4000-8000-000000000003','c5800000-0000-4000-8000-000000000004') order by id loop
   select case_id,id into strict c,f from artales_economic_private.reconciliation_offers where user_id=u;
   select id into old_resolution from public.artales_economic_correction_resolutions where case_id=c;
   w:=public.artales_read_wallet_totals(u);
   select jsonb_agg(to_jsonb(g) order by g.id) into before_grants from public.reader_entitlements g where g.user_id=u and g.entitlement_type='membership_access';
   r:=public.artales_confirm_membership_unwind(a,c,f,'review-boundary-cancel-580');mu:=(r->>'unwind_id')::uuid;
   if u in('c5800000-0000-4000-8000-000000000003'::uuid,'c5800000-0000-4000-8000-000000000004'::uuid) then
     if r->>'code' is distinct from 'manual_benefit_review' or public.artales_read_wallet_totals(u) is distinct from w
       or exists(select 1 from artales_economic_private.reconciliation_membership_unwinds where case_id=c)
       or exists(select 1 from artales_economic_private.at_allocation_returns where user_id=u)
       then raise exception 'Review-only mixed case changed value: %',r; end if;
     continue;
   end if;
   expected:=case when u='c5800000-0000-4000-8000-000000000001'::uuid then 2 else 1 end;
   if r->>'code' is distinct from 'membership_cancelled' or (r->>'returned_at')::int is distinct from expected
     or r->>'removed_at' is distinct from '0'
     or (select count(*) from artales_economic_private.at_allocation_returns where unwind_id=mu)<>expected
     or (select sum(quantity) from artales_economic_private.at_allocation_returns where unwind_id=mu)<>expected
     or (select id from public.artales_economic_correction_resolutions where case_id=c) is distinct from old_resolution
     or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from expected::text
     or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '0'
     or (select jsonb_agg(to_jsonb(g) order by g.id) from public.reader_entitlements g where g.user_id=u and g.entitlement_type='membership_access') is distinct from before_grants
     or exists(select 1 from artales_economic_private.effective_membership_periods(u))
     or not artales_economic_private.care_case_economically_closed(c)
     or public.artales_confirm_membership_unwind(a,c,f,'review-boundary-cancel-580') is distinct from r
     then raise exception 'Three source / partial or zero remainder failed: %',r; end if;
   if u='c5800000-0000-4000-8000-000000000001'::uuid then
     if old_resolution is null or r->>'book_count' is distinct from '1' or r->>'removed_unlocks' is distinct from '1'
       or public.artales_read_effective_reader_access(u,'22222222-2222-4222-8222-222222222222')->>'direct_access' is distinct from 'false'
       or not exists(select 1 from artales_economic_private.at_allocation_returns rt join public.reader_credit_ledger l on l.id=rt.emission_id where rt.unwind_id=mu and l.source='promo')
       or not exists(select 1 from artales_economic_private.at_allocation_returns rt join public.reader_credit_ledger l on l.id=rt.emission_id where rt.unwind_id=mu and l.source='bonus')
       then raise exception 'Partial reversal child book or distinct promo/bonus returns failed'; end if;
   elsif old_resolution is not null or r->>'membership_count' is distinct from '3' or r->>'removed_unlocks' is distinct from '6' then
     raise exception 'Zero remainder created a fake reversal or lost membership count';
   end if;
 end loop;
 raise notice 'PASS: three-source promo/bonus/paid funding, prior partial reversal, zero remainder, expired mixed and unknown-source review-only, linked book and immutable terms';
end;
$$;
reset role;
