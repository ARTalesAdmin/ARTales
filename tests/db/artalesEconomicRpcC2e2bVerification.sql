-- Synthetic only. Exercises current/future periods, alternative funding,
-- exact ordered restore, no double time, direct writer fences and real gate.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5400000-0000-4000-8000-000000000001','reader',true,now(),'ci-future@example.invalid','cs'),
 ('c5400000-0000-4000-8000-000000000002','reader',true,now(),'ci-rollback@example.invalid','en'),
 ('c5400000-0000-4000-8000-000000000003','reader',true,now(),'ci-gate@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid:='c5400000-0000-4000-8000-000000000001'; v uuid:='c5400000-0000-4000-8000-000000000002';
 o uuid;c uuid;e1 uuid;e2 uuid;p1 uuid;p2 uuid;f uuid;t uuid;r jsonb;s jsonb;orig jsonb;
 us1 bigint;first_end timestamptz;
begin
 r:=public.artales_create_manual_qr_order(u,'c2e2b-future','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e2b-original-future',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());e1:=(r->>'entitlement_id')::uuid;
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());e2:=(r->>'entitlement_id')::uuid;
 if e1 is null or e2 is null or e1=e2 then raise exception 'Two period fixture failed'; end if;
 select jsonb_agg(to_jsonb(e) order by e.id) into orig from public.reader_entitlements e where e.id in(e1,e2);
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 select id into t from public.artales_customer_care_tasks where case_id=c;
 begin
   insert into artales_economic_private.membership_pauses(case_id,entitlement_id,actor_id,review_ref)
     values(c,e1,v,'invalid-actor-540');
   raise exception 'Nonadmin direct pause accepted';
 exception when check_violation then
   if sqlerrm<>'Membership pause actor or account invalid' then raise; end if;
 end;
 r:=public.artales_pause_membership(a,c,e1,'review-first-540');p1:=(r->'pause'->>'id')::uuid;
 us1:=(r->'pause'->>'remaining_us')::bigint;
 -- The guard, not caller timestamps, owns a future period's exact duration.
 insert into artales_economic_private.membership_pauses(case_id,entitlement_id,actor_id,review_ref,paused_at,remaining_us)
   values(c,e2,a,'review-future-540','2000-01-01T00:00:00Z',1) returning id into p2;
 r:=public.artales_pause_membership(a,c,e2,'review-future-540');
 if r->'pause'->>'id' is distinct from p2::text or (r->'pause'->>'remaining_us')::bigint<>30*86400000000::bigint
   or (r->'pause'->>'paused_at')::timestamptz<'2026-01-01T00:00:00Z'
   or public.artales_read_wallet_totals(u)->>'held_member_unlocks' is distinct from '4'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '0'
   or public.artales_read_wallet_totals(u)->>'membership_pause_count' is distinct from '2'
   or public.artales_read_customer_care(a,t)->>'membership_pending' is distinct from 'true'
   then raise exception 'Future pause time or allowance failed: %',r; end if;
 -- Raw service writes cannot create a new parallel membership.
 begin
   insert into public.reader_entitlements(user_id,entitlement_type,source,starts_at,expires_at,metadata)
     values(u,'membership_access','manual_grant',clock_timestamp(),clock_timestamp()+interval '10 days','{"plan":"basic"}');
   raise exception 'Raw grant bypass accepted';
 exception when check_violation then
   if sqlerrm<>'New membership requires resolving paused periods' then raise; end if;
 end;
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,4,'promo');
 r:=public.artales_publish_reconciliation_offer(a,c,'review-offer-540');f:=(r->>'offer_id')::uuid;
 if f is null or public.artales_choose_reconciliation(u,f,'alternative_at')->>'choice' is distinct from 'alternative_at'
   then raise exception 'Paused period settlement choice failed: %',r; end if;
 r:=public.artales_confirm_reconciliation_credit(a,c,f,'review-credit-540');
 if r->>'code' is distinct from 'credit_confirmed' then raise exception 'Paused period settlement failed: %',r; end if;
 s:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
 if s->>'status' is distinct from 'closed' or s->>'membership_pending' is distinct from 'true'
   or public.artales_read_customer_care(a,t)->>'economic_closed' is distinct from 'true'
   or not exists(select 1 from jsonb_array_elements(public.artales_list_customer_care_queue(a,0,false)->'tasks') x
     where x->>'id'=t::text and x->>'membership_ready_to_restore'='true')
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '0'
   then raise exception 'Payment closed must not imply restored membership: %',s; end if;
 begin
   perform public.artales_resume_membership(a,p2,'review-resume-future');
   raise exception 'Out of order resume accepted';
 exception when check_violation then
   if sqlerrm<>'Membership settlement or earlier pause unresolved' then raise; end if;
 end;
 r:=public.artales_resume_membership(a,p1,'review-resume-first');first_end:=(r->'pause'->>'effective_end')::timestamptz;
 if r->>'code' is distinct from 'resume_recorded'
   or extract(epoch from (first_end-(r->'pause'->>'effective_start')::timestamptz))*1000000<>us1
   or public.artales_read_wallet_totals(u)->>'held_member_unlocks' is distinct from '2'
   or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'membership_pending' is distinct from 'true'
   then raise exception 'First resume did not preserve second pause: %',r; end if;
 r:=public.artales_resume_membership(a,p2,'review-resume-future');
 if r->>'code' is distinct from 'resume_recorded' or (r->'pause'->>'effective_start')::timestamptz<first_end
   or extract(epoch from ((r->'pause'->>'effective_end')::timestamptz-(r->'pause'->>'effective_start')::timestamptz))*1000000<>30*86400000000::bigint
   or public.artales_read_wallet_totals(u)->>'held_member_unlocks' is distinct from '0'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '4'
   or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'membership_pending' is distinct from 'false'
   or public.artales_read_customer_care(a,t)->>'membership_pending' is distinct from 'false'
   or (select jsonb_agg(to_jsonb(e) order by e.id) from public.reader_entitlements e where e.id in(e1,e2)) is distinct from orig
   then raise exception 'Future restoration or original grant failed: %',r; end if;
 begin
   insert into public.reader_entitlements(user_id,entitlement_type,source,starts_at,expires_at,metadata)
     values(u,'membership_access','manual_grant',clock_timestamp(),clock_timestamp()+interval '90 days','{"plan":"basic"}');
   raise exception 'Raw overlap with restored period accepted';
 exception when check_violation then
   if sqlerrm<>'Membership overlaps a restored period' then raise; end if;
 end;
 raise notice 'PASS: multiple periods, full future duration, actual alternative settlement, separate restoration task, ordered nonoverlapping resume and raw writer fence';
end;
$$;
reset role;

-- Force failure of both Inbox events; real transactional rollback, no emails.
create function public.ci_fail_membership_notice() returns trigger language plpgsql as $$
begin
 if new.user_id='c5400000-0000-4000-8000-000000000002'::uuid
   and new.delivery_key like ('membership:'||current_setting('artales.ci.fail_membership_notice',true)||':%') then
   raise exception 'CI membership notice failure' using errcode='23514';
 end if;
 return new;
end;
$$;
create trigger ci_fail_membership_notice before insert on public.artales_inbox_messages for each row execute function public.ci_fail_membership_notice();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5400000-0000-4000-8000-000000000002';
 o uuid;c uuid;e uuid;p uuid;r jsonb;before_wallet jsonb;
begin
 r:=public.artales_create_manual_qr_order(u,'c2e2b-rollback','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e2b-original-rollback',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());e:=(r->>'entitlement_id')::uuid;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 before_wallet:=public.artales_read_wallet_totals(u);
 perform set_config('artales.ci.fail_membership_notice','pause',true);
 begin
   perform public.artales_pause_membership(a,c,e,'review-pause-rollback');
   raise exception 'Pause notice failure did not propagate';
 exception when check_violation then
   if sqlerrm<>'CI membership notice failure' then raise; end if;
 end;
 if public.artales_read_wallet_totals(u) is distinct from before_wallet
   or exists(select 1 from artales_economic_private.membership_pauses where case_id=c)
   then raise exception 'Pause partially committed'; end if;
 perform set_config('artales.ci.fail_membership_notice','resume',true);
 r:=public.artales_pause_membership(a,c,e,'review-pause-rollback');p:=(r->'pause'->>'id')::uuid;
 perform public.artales_dismiss_economic_correction(c,a,'review-dismiss-rollback');
 before_wallet:=public.artales_read_wallet_totals(u);
 begin
   perform public.artales_resume_membership(a,p,'review-resume-rollback');
   raise exception 'Resume notice failure did not propagate';
 exception when check_violation then
   if sqlerrm<>'CI membership notice failure' then raise; end if;
 end;
 if public.artales_read_wallet_totals(u) is distinct from before_wallet
   or exists(select 1 from artales_economic_private.membership_resumptions where pause_id=p)
   then raise exception 'Resume partially committed'; end if;
 perform set_config('artales.ci.fail_membership_notice','none',true);
 r:=public.artales_resume_membership(a,p,'review-resume-rollback');
 if r->>'code' is distinct from 'resume_recorded' then raise exception 'Resume retry failed: %',r; end if;
 raise notice 'PASS: pause and resume roll back with failed Inbox delivery and retry exactly once';
end;
$$;
reset role;
drop trigger ci_fail_membership_notice on public.artales_inbox_messages;
drop function public.ci_fail_membership_notice();

set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5400000-0000-4000-8000-000000000003';
 w uuid:='22222222-2222-4222-8222-222222222222';w2 uuid:='33333333-3333-4333-8333-333333333333';
 o uuid;c uuid;e uuid;p uuid;r jsonb;
begin
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo');
 r:=public.use_at_credit_online_unlock(u,w);
 if r->>'code' is distinct from 'credit_unlock_used' then raise exception 'Independent book fixture failed: %',r; end if;
 r:=public.artales_create_manual_qr_order(u,'c2e2b-access','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e2b-original-access',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(u,'library',4,0,0,true,gen_random_uuid());e:=(r->>'entitlement_id')::uuid;
 if e is null or public.artales_read_effective_reader_access(u,w2)->>'library_access' is distinct from 'true' then raise exception 'Library fixture failed: %',r; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_pause_membership(a,c,e,'review-access-pause');p:=(r->'pause'->>'id')::uuid;
 if public.artales_read_effective_reader_access(u,w2)->>'library_access' is distinct from 'false'
   or public.artales_read_effective_reader_access(u,w2)->>'direct_access' is distinct from 'false'
   or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'true'
   or public.artales_read_effective_reader_access(u,w)->>'internal_access' is distinct from 'false'
   or public.artales_read_effective_reader_access(a,w)->>'internal_access' is distinct from 'true'
   or public.artales_read_effective_reader_access(u,gen_random_uuid())->>'ok' is distinct from 'false'
   then raise exception 'Effective reader gate did not isolate paid membership'; end if;
 perform public.artales_settle_economic_correction(c,a,'replacement_verified','review-access-payment','manual_qr_sha256:'||repeat('9',64),500,'EUR');
 if public.artales_read_effective_reader_access(u,w2)->>'library_access' is distinct from 'false' then raise exception 'Premature access after payment'; end if;
 r:=public.artales_resume_membership(a,p,'review-access-resume');
 if r->>'code' is distinct from 'resume_recorded' or public.artales_read_effective_reader_access(u,w2)->>'library_access' is distinct from 'true'
   or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'true' then raise exception 'Restored effective reader gate failed: %',r; end if;
 raise notice 'PASS: reader/media access projection, independent book, internal role, missing work, full replacement and actual restoration';
end;
$$;
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub','c5400000-0000-4000-8000-000000000003',false);
do $$
begin
 begin
   perform public.artales_read_effective_reader_access('c5400000-0000-4000-8000-000000000002','22222222-2222-4222-8222-222222222222');
   raise exception 'Direct cross-account access RPC exposed';
 exception when insufficient_privilege then null;
 end;
end;
$$;
reset role;
