-- Exact time math, no invented retroactive pause, no DST rounding.
do $$
begin
 if artales_economic_private.membership_remaining_us('2026-01-01Z','2026-01-31Z','2026-01-06Z')<>25*86400000000::bigint
   or artales_economic_private.membership_remaining_us('2026-01-01Z','2026-01-31Z','2025-12-20Z')<>30*86400000000::bigint
   or artales_economic_private.membership_remaining_us('2026-01-01Z','2026-01-31Z','2026-01-31Z')<>0
   or artales_economic_private.membership_remaining_us('2026-01-01Z','2026-01-01 00:00:00.000005Z','2026-01-01 00:00:00.000002Z')<>3
   then raise exception 'Exact membership time arithmetic failed'; end if;
end;
$$;
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5300000-0000-4000-8000-000000000001','reader',true,now(),'ci-pause@example.invalid','cs'),
 ('c5300000-0000-4000-8000-000000000002','reader',true,now(),'ci-mixed@example.invalid','en'),
 ('c5300000-0000-4000-8000-000000000003','reader',true,now(),'ci-library@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid:='c5300000-0000-4000-8000-000000000001'; v uuid:='c5300000-0000-4000-8000-000000000002';
 w uuid:='22222222-2222-4222-8222-222222222222'; w2 uuid:='33333333-3333-4333-8333-333333333333';
 o uuid; c uuid; f uuid; p uuid; e uuid; e2 uuid; allowance uuid; task uuid; r jsonb; s jsonb; before_grant jsonb; before_other jsonb;
 us bigint; end_other timestamptz; resumed_start timestamptz; resumed_end timestamptz;
begin
 r:=public.artales_create_manual_qr_order(u,'c2e-pause-original','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e-pause-original',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());e:=(r->>'entitlement_id')::uuid;allowance:=(r->>'allowance_id')::uuid;
 if r->>'code' is distinct from 'activated' then raise exception 'Membership fixture failed: %',r; end if;
 perform public.use_member_online_unlock(u,w);
 -- Later independent period must not be moved or charged again. Original
 -- disputed source is put on hold before the next activation.
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 select id into task from public.artales_customer_care_tasks where case_id=c;
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,4,'promo');
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());e2:=(r->>'entitlement_id')::uuid;
 if r->>'code' is distinct from 'activated' then raise exception 'Independent period fixture failed: %',r; end if;
 select to_jsonb(x) into before_grant from public.reader_entitlements x where id=e;
 select to_jsonb(x),expires_at into before_other,end_other from public.reader_entitlements x where id=e2;
 if public.artales_pause_membership(v,c,e,'review-pause-001')->>'code' is distinct from 'invalid_actor' then raise exception 'Pause actor bypass'; end if;
 r:=public.artales_pause_membership(a,c,e,'review-pause-001');p:=(r->'pause'->>'id')::uuid;
 if r->>'code' is distinct from 'pause_recorded' or p is null
   or public.artales_pause_membership(a,c,e,'review-pause-001') is distinct from r
   or public.artales_pause_membership(a,c,e,'review-pause-002')->>'code' is distinct from 'pause_conflict'
   or exists(select 1 from artales_economic_private.effective_membership_periods(u) x where x.id=e)
   or not exists(select 1 from artales_economic_private.effective_membership_periods(u) x where x.id=e2)
   or public.artales_read_wallet_totals(u)->>'held_member_unlocks' is distinct from '1'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '2'
   or public.artales_read_wallet_totals(u)->'membership' is distinct from 'null'::jsonb
   or public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid())->>'code' is distinct from 'membership_paused'
   or (select to_jsonb(x) from public.reader_entitlements x where id=e) is distinct from before_grant
   or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='membership:pause:'||p)<>1 then
   raise exception 'Pause enforcement, balance, notice or replay failed: %',r; end if;
 us:=(r->'pause'->>'remaining_us')::bigint;
 if us<=0 or us>30*86400000000::bigint then raise exception 'Invalid frozen duration'; end if;
 begin
   update public.reader_entitlements set is_active=false where id=e;
   raise exception 'Original pause grant update accepted';
 exception when check_violation then
   if sqlerrm<>'Paused membership original grant is immutable' then raise; end if;
 end;
 -- Another available allowance remains usable, never take the paused one.
 r:=public.use_member_online_unlock(u,w2);
 if r->>'code' is distinct from 'member_unlock_used' or exists(select 1 from artales_economic_private.member_allocations x
   where x.debit_id=(r->>'debit_id')::uuid and x.emission_id=allowance)
   or artales_economic_private.member_emission_remaining(allowance,u)<>1 then raise exception 'Paused allowance spent'; end if;
 begin
   perform public.artales_resume_membership(a,p,'review-resume-001');
   raise exception 'Resume before settlement accepted';
 exception when check_violation then
   if sqlerrm<>'Membership settlement or earlier pause unresolved' then raise; end if;
 end;
 perform public.artales_dismiss_economic_correction(c,a,'review-dismiss-530');
 if public.artales_record_customer_care_event(a,task,gen_random_uuid(),0,'review_completed','review-close-530',clock_timestamp())->>'code'
   is distinct from 'membership_pause_open' then raise exception 'Care closed before restored membership'; end if;
 r:=public.artales_resume_membership(a,p,'review-resume-001');
 resumed_start:=(r->'pause'->>'effective_start')::timestamptz;resumed_end:=(r->'pause'->>'effective_end')::timestamptz;
 if r->>'code' is distinct from 'resume_recorded' or resumed_start is distinct from end_other
   or extract(epoch from (resumed_end-resumed_start))*1000000<>us
   or public.artales_resume_membership(a,p,'review-resume-001') is distinct from r
   or public.artales_resume_membership(a,p,'review-resume-002')->>'code' is distinct from 'resume_conflict'
   or public.artales_read_wallet_totals(u)->>'held_member_unlocks' is distinct from '0'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '2'
   or not exists(select 1 from artales_economic_private.effective_membership_periods(u) x where x.id=e and x.starts_at=resumed_start and x.expires_at=resumed_end)
   or (select to_jsonb(x) from public.reader_entitlements x where id=e) is distinct from before_grant
   or (select to_jsonb(x) from public.reader_entitlements x where id=e2) is distinct from before_other
   or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='membership:resume:'||p)<>1 then
   raise exception 'Exact resume, independent period, allowance or notice failed: %',r; end if;
 if public.artales_record_customer_care_event(a,task,gen_random_uuid(),0,'review_completed','review-close-530',clock_timestamp())->>'kind' is distinct from 'review_completed'
   then raise exception 'Care close after resume failed'; end if;
 -- Mixed funding: one AT from independent promo then one from paid source.
 insert into public.reader_credit_ledger(user_id,amount,source) values(v,1,'promo');
 r:=public.artales_create_manual_qr_order(v,'c2e-pause-mixed','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e-pause-mixed',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(v,'basic',2,2,0,false,gen_random_uuid());e:=(r->>'entitlement_id')::uuid;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 begin
   perform public.artales_pause_membership(a,c,e,'review-mixed-530');
   raise exception 'Mixed funding pause accepted';
 exception when check_violation then
   if sqlerrm<>'Membership funding requires individual review' then raise; end if;
 end;
 if not exists(select 1 from artales_economic_private.effective_membership_periods(v) x where x.id=e)
   or public.artales_read_case_membership_pauses(v,c)->>'ok' is distinct from 'false' then raise exception 'Mixed or actor boundary failed'; end if;
 raise notice 'PASS: exact freeze, member allowance isolation, unchanged original and independent terms, replay, reviewed resume and mixed funding guard';
end;
$$;
reset role;

-- Explicit library plan test on synthetic pricebook, restore original terms
-- is unnecessary: isolated suite terminates here.
insert into public.membership_plans(code,name,intro_price_eur,monthly_online_unlocks,monthly_at_credits,unlimited_online_reading,is_active)
 values('library','Synthetic Library',4,0,0,true,true)
 on conflict(code) do update set intro_price_eur=4,monthly_online_unlocks=0,monthly_at_credits=0,unlimited_online_reading=true,is_active=true;
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5300000-0000-4000-8000-000000000003';
 w uuid:='22222222-2222-4222-8222-222222222222';o uuid;c uuid;e uuid;p uuid;r jsonb;before_wallet jsonb;
begin
 r:=public.artales_create_manual_qr_order(u,'c2e-pause-library','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e-pause-library',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(u,'library',4,0,0,true,gen_random_uuid());e:=(r->>'entitlement_id')::uuid;
 if r->>'code' is distinct from 'activated' or public.artales_read_wallet_totals(u)->>'library_access' is distinct from 'true'
   then raise exception 'Library fixture failed: %',r; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_pause_membership(a,c,e,'review-library-530');p:=(r->'pause'->>'id')::uuid;
 before_wallet:=public.artales_read_wallet_totals(u);
 if before_wallet->>'library_access' is distinct from 'false'
   or public.use_at_credit_online_unlock(u,w)->>'code' is distinct from 'not_enough_credit'
   or public.use_member_online_unlock(u,w)->>'code' is distinct from 'not_enough_member_unlocks' then raise exception 'Paused library gate bypass'; end if;
 perform public.artales_dismiss_economic_correction(c,a,'review-library-dismiss');
 r:=public.artales_resume_membership(a,p,'review-library-resume');
 if r->>'code' is distinct from 'resume_recorded' or public.artales_read_wallet_totals(u)->>'library_access' is distinct from 'true'
   or public.use_at_credit_online_unlock(u,w)->>'code' is distinct from 'already_unlocked'
   or public.use_member_online_unlock(u,w)->>'code' is distinct from 'already_unlocked' then raise exception 'Restored library gate failed'; end if;
 raise notice 'PASS: actual Library gate suspended and restored across wallet and unlock RPCs';
end;
$$;
reset role;
