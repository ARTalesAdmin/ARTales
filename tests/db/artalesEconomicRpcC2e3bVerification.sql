-- Synthetic only. Original paid grants commit before cancellation.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5600000-0000-4000-8000-000000000001','reader',true,now(),'ci-membership-cancel@example.invalid','cs'),
 ('c5600000-0000-4000-8000-000000000002','reader',true,now(),'ci-membership-mixed@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5600000-0000-4000-8000-000000000001';
 v uuid:='c5600000-0000-4000-8000-000000000002';w uuid:='22222222-2222-4222-8222-222222222222';
 w2 uuid:='33333333-3333-4333-8333-333333333333';o uuid;c uuid;e uuid;f uuid;r jsonb;
begin
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo');
 perform public.use_at_credit_online_unlock(u,w2);
 r:=public.artales_create_manual_qr_order(u,'c2e3b-membership','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3b-original',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());e:=(r->>'entitlement_id')::uuid;
 if e is null then raise exception 'Membership fixture failed: %',r; end if;
 if public.use_member_online_unlock(u,w)->>'code' is distinct from 'member_unlock_used' then raise exception 'Member book fixture failed'; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 -- Independent next period uses independent AT, its original dates survive.
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,4,'promo');
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
 if r->>'code' is distinct from 'activated' then raise exception 'Independent period fixture failed: %',r; end if;
 r:=public.artales_pause_membership(a,c,e,'review-pause-560');
 if r->>'code' is distinct from 'pause_recorded' then raise exception 'Pause fixture failed: %',r; end if;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-offer-560');f:=(r->>'offer_id')::uuid;
 if f is null or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'membership_unwind_eligible' is distinct from 'true'
   or public.artales_confirm_membership_unwind(a,c,f,'review-cancel-560')->>'code' is distinct from 'consent_required'
   or public.artales_choose_reconciliation(u,f,'unwind_review')->>'choice' is distinct from 'unwind_review'
   then raise exception 'Membership offer or consent fixture failed: %',r; end if;
 insert into public.reader_credit_ledger(user_id,amount,source) values(v,1,'promo');
 r:=public.artales_create_manual_qr_order(v,'c2e3b-mixed','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3b-mixed-original',500,'EUR',a);
 perform public.activate_reader_membership_with_credits(v,'basic',2,2,0,false,gen_random_uuid());
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-mixed-560');f:=(r->>'offer_id')::uuid;
 perform public.artales_choose_reconciliation(v,f,'unwind_review');
 if public.artales_confirm_membership_unwind(a,c,f,'review-mixed-cancel')->>'code' is distinct from 'manual_benefit_review'
   then raise exception 'Mixed membership incorrectly cancellable'; end if;
end;
$$;
reset role;
create function public.ci_fail_member_cancel_notice() returns trigger language plpgsql as $$
begin
 if new.user_id='c5600000-0000-4000-8000-000000000001'::uuid and new.delivery_key like 'care:membership-cancel:%'
   and current_setting('artales.ci.fail_member_cancel',true)='yes'
 then raise exception 'CI membership cancellation notice failure' using errcode='23514'; end if;
 return new;
end;
$$;
create trigger ci_fail_member_cancel_notice before insert on public.artales_inbox_messages for each row execute function public.ci_fail_member_cancel_notice();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5600000-0000-4000-8000-000000000001';
 w uuid:='22222222-2222-4222-8222-222222222222';w2 uuid:='33333333-3333-4333-8333-333333333333';
 f uuid;c uuid;p uuid;t uuid;e uuid;allowance uuid;mu uuid;r jsonb;s jsonb;wallet jsonb;original jsonb;other_grants jsonb;
begin
 select id,case_id into strict f,c from artales_economic_private.reconciliation_offers where user_id=u;
 select id,entitlement_id,allowance_id into strict p,e,allowance from artales_economic_private.membership_pauses where case_id=c;
 select id into t from public.artales_customer_care_tasks where case_id=c;
 select to_jsonb(g) into original from public.reader_entitlements g where id=e;
 select jsonb_agg(to_jsonb(g) order by g.id) into other_grants from public.reader_entitlements g
   where user_id=u and id<>e and (entitlement_type='membership_access' or work_id=w2);
 wallet:=public.artales_read_wallet_totals(u);
 perform set_config('artales.ci.fail_member_cancel','yes',true);
 begin
   perform public.artales_confirm_membership_unwind(a,c,f,'review-cancel-560');
   raise exception 'Expected cancellation notice failure';
 exception when check_violation then
   if sqlerrm<>'CI membership cancellation notice failure' then raise; end if;
 end;
 if public.artales_read_wallet_totals(u) is distinct from wallet
   or exists(select 1 from artales_economic_private.reconciliation_membership_unwinds where case_id=c)
   or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'true'
   then raise exception 'Membership cancellation partially committed'; end if;
 perform set_config('artales.ci.fail_member_cancel','no',true);
 r:=public.artales_confirm_membership_unwind(a,c,f,'review-cancel-560');mu:=(r->>'unwind_id')::uuid;
 if r->>'code' is distinct from 'membership_cancelled' or r->>'membership_count' is distinct from '1'
   or r->>'book_count' is distinct from '1' or r->>'removed_unlocks' is distinct from '1' or r->>'removed_at' is distinct from '3'
   or public.artales_confirm_membership_unwind(a,c,f,'review-cancel-560') is distinct from r
   or public.artales_confirm_membership_unwind(a,c,f,'review-cancel-other')->>'code' is distinct from 'unwind_conflict'
   or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '2'
   or public.artales_read_wallet_totals(u)->>'held_member_unlocks' is distinct from '0'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '2'
   or public.artales_read_wallet_totals(u)->>'membership_pause_count' is distinct from '0'
   or artales_economic_private.member_emission_remaining(allowance,u)<>0
   or exists(select 1 from artales_economic_private.effective_membership_periods(u) x where x.id=e)
   or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'false'
   or public.artales_read_effective_reader_access(u,w2)->>'direct_access' is distinct from 'true'
   or (select to_jsonb(g) from public.reader_entitlements g where id=e) is distinct from original
   or (select jsonb_agg(to_jsonb(g) order by g.id) from public.reader_entitlements g
     where user_id=u and id<>e and (entitlement_type='membership_access' or work_id=w2)) is distinct from other_grants
   or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:membership-cancel:'||mu)<>1
   then raise exception 'Exact membership cancellation/other purchases/receipt failed: %',r; end if;
 s:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
 if s->>'status' is distinct from 'closed' or s->>'membership_pending' is distinct from 'false'
   or s->'membership_unwind'->>'removed_unlocks' is distinct from '1'
   or public.artales_read_customer_care(a,t)->>'economic_closed' is distinct from 'true'
   or public.artales_read_case_membership_pauses(a,c)->'pauses'->0->>'cancelled_at' is null then raise exception 'Terminal projection failed: %',s; end if;
 begin
   perform public.artales_resume_membership(a,p,'review-invalid-resume');
   raise exception 'Cancelled membership restored';
 exception when check_violation then
   if sqlerrm<>'Cancelled membership cannot be restored' then raise; end if;
 end;
 begin
   insert into public.reader_member_unlock_ledger(user_id,amount,source,metadata) values(u,-1,'admin_adjustment',
    jsonb_build_object('kind','membership_cancel_allowance','membership_unwind_id',mu,'allowance_id',allowance));
   raise exception 'Repeated allowance debit accepted';
 exception when check_violation then
   if sqlerrm<>'Member cancellation debit requires exact evidence' then raise; end if;
 end;
 if public.artales_record_customer_care_event(a,t,gen_random_uuid(),0,'review_completed','review-close-560',clock_timestamp())->>'kind' is distinct from 'review_completed'
   then raise exception 'Cancelled pause still blocks care'; end if;
 r:=public.use_member_online_unlock(u,w);
 if r->>'code' is distinct from 'member_unlock_used' or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'true'
   or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'status' is distinct from 'closed'
   then raise exception 'Repurchase after membership cancellation failed: %',r; end if;
 raise notice 'PASS: membership cancellation, exact allowance debit, downstream book, independent period, rollback, replay, terminal pause and repurchase';
end;
$$;
reset role;
drop trigger ci_fail_member_cancel_notice on public.artales_inbox_messages;
drop function public.ci_fail_member_cancel_notice();
