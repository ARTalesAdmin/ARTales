-- Synthetic PG17 only. Previously expired mixed fixture has unused allowance.
-- Owner approved retention of both used and unused units, without issuance.
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5800000-0000-4000-8000-000000000003';
 c uuid;f uuid;w jsonb;q jsonb;r jsonb;d text;g jsonb;ml jsonb;allowance uuid;
begin
 select id,case_id into strict f,c from artales_economic_private.reconciliation_offers where user_id=u;
 q:=public.artales_read_elapsed_membership_loss(a,c);
 if q->>'status' is distinct from 'eligible' or q->'quote'->>'retained_unlocks' is distinct from '2'
   or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'status' is distinct from 'stale'
   or public.artales_publish_reconciliation_offer(a,c,'review-new-expired')->>'code' is distinct from 'review_required'
   or public.artales_confirm_membership_unwind(a,c,f,'review-expired-unwind')->>'code' is distinct from 'stale_offer'
   then raise exception 'Expired allowance quote or ordinary cancellation gate failed: %',q; end if;
 d:=q->'quote'->>'review_digest';
 -- A reader may use a retained unit while the case is being reviewed;
 -- the old quote must not be used, even though no benefit is confiscated.
 if public.use_member_online_unlock(u,'22222222-2222-4222-8222-222222222222')->>'code' is distinct from 'member_unlock_used'
   then raise exception 'Retained unit could not be used during elapsed review'; end if;
 w:=public.artales_read_wallet_totals(u);
 if public.artales_confirm_elapsed_membership_loss(a,c,'review-retain-units',true,d)->>'code' is distinct from 'stale_review'
   or public.artales_read_wallet_totals(u) is distinct from w then raise exception 'Stale allowance review changed value'; end if;
 q:=public.artales_read_elapsed_membership_loss(a,c);
 if q->>'status' is distinct from 'eligible' or q->'quote'->>'retained_unlocks' is distinct from '1'
   or q->'quote'->>'book_count' is distinct from '1' or q->'quote'->>'review_digest' is not distinct from d
   then raise exception 'Updated allowance quote incorrect: %',q; end if;
 d:=q->'quote'->>'review_digest';
end;
$$;
-- Commit the new book grant before the loss closure; deferred original
-- benefit proofs must see their original grant, not any later changes.
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5800000-0000-4000-8000-000000000003';
 c uuid;f uuid;q jsonb;r jsonb;d text;g jsonb;ml jsonb;allowance uuid;
 spend jsonb;wallet jsonb;replay jsonb;first_access jsonb;second_access jsonb;
begin
 select id,case_id into strict f,c from artales_economic_private.reconciliation_offers where user_id=u;
 q:=public.artales_read_elapsed_membership_loss(a,c);d:=q->'quote'->>'review_digest';
 select id into strict allowance from public.reader_member_unlock_ledger where user_id=u and amount=2 and source='membership_activation';
 select jsonb_agg(to_jsonb(x) order by x.id) into g from public.reader_entitlements x where user_id=u;
 select jsonb_agg(to_jsonb(x) order by x.id) into ml from public.reader_member_unlock_ledger x where user_id=u;
 r:=public.artales_confirm_elapsed_membership_loss(a,c,'review-retain-units',true,d);
 if r->>'code' is distinct from 'commercial_loss_accepted' or r->'loss'->>'retained_unlocks' is distinct from '1'
   or r->'loss'->>'book_count' is distinct from '1' or r->'loss'->>'accepted_at' is distinct from '1'
   or r->'loss'->>'removed_at' is distinct from '4'
   or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '0'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '1'
   or artales_economic_private.member_emission_remaining(allowance,u) is distinct from 1::bigint
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_entitlements x where user_id=u) is distinct from g
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_member_unlock_ledger x where user_id=u) is distinct from ml
   or exists(select 1 from artales_economic_private.at_allocation_returns where user_id=u)
   or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'status' is distinct from 'closed'
   then raise exception 'Retained allowance closure failed: %',r; end if;
 if not exists(select 1 from public.artales_inbox_messages where user_id=u
   and delivery_key='care:elapsed-membership-loss:'||(r->'loss'->>'id')
   and body_cs like '%Nevyužitá členská odemčení vám také zůstávají.%'
   and body_en like '%You also keep your unused member unlocks.%')
   then raise exception 'Retained allowance receipt missing'; end if;
 -- Separate the volatile write and stable reads into individual statements.
 -- A STABLE SQL read in the same expression as a write sees that statement's
 -- initial snapshot, not necessarily the new wallet/grant. Do not weaken any
 -- assertion or change the runtime reader/wallet volatility to satisfy a test.
 spend:=public.use_member_online_unlock(u,'33333333-3333-4333-8333-333333333333');
 if spend->>'code' is distinct from 'member_unlock_used'
   then raise exception 'Retained allowance post-closure spend failed: %',spend; end if;
 wallet:=public.artales_read_wallet_totals(u);
 if wallet->>'member_unlock_balance' is distinct from '0'
   or wallet->>'available_at_credit' is distinct from '0'
   or artales_economic_private.member_emission_remaining(allowance,u) is distinct from 0::bigint
   then raise exception 'Retained allowance post-spend conservation failed: %',wallet; end if;
 replay:=public.artales_confirm_elapsed_membership_loss(a,c,'review-retain-units',true,d);
 if replay is distinct from r
   then raise exception 'Historical loss receipt changed after spend: expected %, got %',r,replay; end if;
 first_access:=public.artales_read_effective_reader_access(u,'22222222-2222-4222-8222-222222222222');
 second_access:=public.artales_read_effective_reader_access(u,'33333333-3333-4333-8333-333333333333');
 if first_access->>'direct_access' is distinct from 'true'
   then raise exception 'Previously retained book access failed: %',first_access; end if;
 if second_access->>'direct_access' is distinct from 'true'
   then raise exception 'New retained book access failed: %',second_access; end if;
 if (select count(*) from public.artales_inbox_messages where user_id=u
     and delivery_key='care:elapsed-membership-loss:'||(r->'loss'->>'id'))<>1
   then raise exception 'Historical loss replay duplicated customer receipt'; end if;
 raise notice 'PASS: elapsed mixed member preserves unused and used unlocks, stale review after spend, no issuance, exact remaining AT, later spend and immutable receipt';
end;
$$;
reset role;
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5900000-0000-4000-8000-000000000001','reader',true,now(),'ci-loss-library@example.invalid','cs'),
 ('c5900000-0000-4000-8000-000000000002','reader',true,now(),'ci-loss-mixed@example.invalid','en'),
 ('c5900000-0000-4000-8000-000000000003','reader',true,now(),'ci-loss-fraud@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid; o uuid;c uuid;d uuid;e uuid;m uuid;
 s timestamptz:=clock_timestamp()-interval '31 days';t timestamptz:=s+interval '30 days';r jsonb;plan text;cost int;units int;
begin
 for u in select id from public.profiles where id in('c5900000-0000-4000-8000-000000000001','c5900000-0000-4000-8000-000000000002','c5900000-0000-4000-8000-000000000003') order by id loop
   d:=gen_random_uuid();e:=gen_random_uuid();m:=null;plan:='library';cost:=4;units:=0;
   if u='c5900000-0000-4000-8000-000000000002'::uuid then
     plan:='basic';cost:=2;units:=2;m:=gen_random_uuid();
     insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo');
   end if;
   r:=public.artales_create_manual_qr_order(u,'c2e3d-order-'||u,'credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
   perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3d-payment-'||u,500,'EUR',a);
   insert into public.reader_credit_ledger(id,user_id,amount,source,metadata) values(d,u,-cost,'credit_spend',
    jsonb_build_object('kind','membership_activation','plan',plan,'starts_at',s,'expires_at',t,
     'economic_benefit_v1',jsonb_build_object('entitlement_id',e,'allowance_id',m),
     'economic_request',jsonb_build_object('member_unlocks',units,'price_at',cost,'tier',plan)));
   if units>0 then
     insert into public.reader_member_unlock_ledger(id,user_id,amount,source,metadata) values(m,u,units,'membership_activation',
       jsonb_build_object('kind','membership_unlock_allowance','economic_funding_v1',jsonb_build_object('ledger','at','debit_id',d),
       'plan',plan,'starts_at',s,'expires_at',t));
   end if;
   insert into public.reader_entitlements(id,user_id,entitlement_type,source,starts_at,expires_at,metadata) values(e,u,'membership_access','subscription_monthly',s,t,
     jsonb_build_object('plan',plan,'price_at',cost,'member_unlocks',units,'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',d)));
   if units>0 then
     if public.use_member_online_unlock(u,'22222222-2222-4222-8222-222222222222')->>'code' is distinct from 'member_unlock_used'
       or public.use_member_online_unlock(u,'33333333-3333-4333-8333-333333333333')->>'code' is distinct from 'member_unlock_used'
       then raise exception 'Elapsed books fixture failed'; end if;
   end if;
   r:=public.artales_open_economic_correction(o,a,case when u='c5900000-0000-4000-8000-000000000003'::uuid then 'fraud' else 'payment_failure' end);
   c:=(r->>'case_id')::uuid;
   if c is null then raise exception 'Elapsed case fixture failed: %',r; end if;
   if u='c5900000-0000-4000-8000-000000000002'::uuid then
     r:=public.artales_settle_economic_correction(c,a,'remaining_reversed','review-prior-loss-590',null,null,null);
     if r->>'code' is distinct from 'remaining_reversed' or r->>'reversed_at_credit' is distinct from '4' then raise exception 'Prior reversal fixture: %',r; end if;
   end if;
 end loop;
end;
$$;
reset role;
create function public.ci_fail_elapsed_loss_notice() returns trigger language plpgsql as $$
begin
 if new.user_id='c5900000-0000-4000-8000-000000000001'::uuid and new.delivery_key like 'care:elapsed-membership-loss:%'
 and current_setting('artales.ci.fail_elapsed_loss',true)='yes'
 then raise exception 'CI elapsed loss notice failure' using errcode='23514'; end if;
 return new;
end;
$$;
create trigger ci_fail_elapsed_loss_notice before insert on public.artales_inbox_messages for each row execute function public.ci_fail_elapsed_loss_notice();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid;c uuid;r jsonb;q jsonb;w jsonb;g jsonb;old_resolution uuid;l uuid;task uuid;
begin
 for u in select id from public.profiles where id in('c5900000-0000-4000-8000-000000000001','c5900000-0000-4000-8000-000000000002','c5900000-0000-4000-8000-000000000003') order by id loop
   select x.id into strict c from public.artales_economic_correction_cases x join public.orders o on o.id=x.order_id where o.user_id=u;
   w:=public.artales_read_wallet_totals(u);
   q:=public.artales_read_elapsed_membership_loss(a,c);
   if u='c5900000-0000-4000-8000-000000000003'::uuid then
     if q->>'status' is distinct from 'not_applicable' or public.artales_confirm_elapsed_membership_loss(a,c,'review-fraud-loss',true,repeat('0',64))->>'code' is distinct from 'manual_benefit_review'
       or public.artales_read_wallet_totals(u) is distinct from w then raise exception 'Fraud loss bypass'; end if;
     continue;
   end if;
   if q->>'status' is distinct from 'eligible'
     or public.artales_confirm_elapsed_membership_loss(a,c,'review-loss-590',false,q->'quote'->>'review_digest')->>'code' is distinct from 'invalid_attestation'
     or public.artales_confirm_elapsed_membership_loss(u,c,'review-loss-590',true,q->'quote'->>'review_digest')->>'code' is distinct from 'invalid_actor'
     or public.artales_confirm_elapsed_membership_loss(a,c,'review-loss-590',true,repeat('0',64))->>'code' is distinct from 'stale_review'
     or public.artales_publish_reconciliation_offer(a,c,'review-loss-offer')->>'code' is distinct from 'review_required'
     then raise exception 'Elapsed loss eligibility or offer gate failed: %',q; end if;
   select jsonb_agg(to_jsonb(e) order by e.id) into g from public.reader_entitlements e where e.user_id=u;
   select id into old_resolution from public.artales_economic_correction_resolutions where case_id=c;
   if u='c5900000-0000-4000-8000-000000000001'::uuid then
     begin
       perform public.artales_settle_economic_correction(c,a,'replacement_verified','review-forbidden-charge','manual_qr_sha256:'||repeat('d',64),500,'EUR');
       raise exception 'Ordinary elapsed repayment accepted';
     exception when check_violation then
       if sqlerrm<>'Elapsed membership requires reviewed loss policy' then raise; end if;
     end;
     perform set_config('artales.ci.fail_elapsed_loss','yes',true);
     begin
       perform public.artales_confirm_elapsed_membership_loss(a,c,'review-loss-590',true,q->'quote'->>'review_digest');
       raise exception 'Expected notice failure';
     exception when check_violation then
       if sqlerrm<>'CI elapsed loss notice failure' then raise; end if;
     end;
     if public.artales_read_wallet_totals(u) is distinct from w
       or exists(select 1 from artales_economic_private.elapsed_membership_losses where case_id=c)
       or exists(select 1 from public.artales_economic_correction_resolutions where case_id=c)
       then raise exception 'Partial loss committed'; end if;
   end if;
   perform set_config('artales.ci.fail_elapsed_loss','no',true);
   r:=public.artales_confirm_elapsed_membership_loss(a,c,'review-loss-590',true,q->'quote'->>'review_digest');l:=(r->'loss'->>'id')::uuid;
   if r->>'code' is distinct from 'commercial_loss_accepted' or r->'loss'->>'accepted_at' is distinct from q->'quote'->>'accepted_at'
     or r->'loss'->>'removed_at' is distinct from q->'quote'->>'removed_at'
     or public.artales_confirm_elapsed_membership_loss(a,c,'review-loss-590',true,q->'quote'->>'review_digest') is distinct from r
     or public.artales_confirm_elapsed_membership_loss(a,c,'review-loss-conflict',true,q->'quote'->>'review_digest')->>'code' is distinct from 'loss_conflict'
     or public.artales_dismiss_economic_correction(c,a,'review-loss-590')->>'code' is distinct from 'resolution_conflict'
     or public.artales_read_elapsed_membership_loss(a,c)->>'status' is distinct from 'closed'
     or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '0'
     or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '0'
     or (select jsonb_agg(to_jsonb(e) order by e.id) from public.reader_entitlements e where e.user_id=u) is distinct from g
     or exists(select 1 from artales_economic_private.at_allocation_returns where user_id=u)
     or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:elapsed-membership-loss:'||l)<>1
     or public.artales_read_economic_correction(c,a)->>'can_replace' is distinct from 'false'
     then raise exception 'Loss closure, conservation or immutable grants failed: %',r; end if;
   if u='c5900000-0000-4000-8000-000000000002'::uuid then
     if r->'loss'->>'accepted_at' is distinct from '1' or r->'loss'->>'removed_at' is distinct from '0'
       or r->'loss'->>'previously_reversed_at' is distinct from '4' or r->'loss'->>'book_count' is distinct from '2'
       or (select id from public.artales_economic_correction_resolutions where case_id=c) is distinct from old_resolution
       or public.artales_read_effective_reader_access(u,'22222222-2222-4222-8222-222222222222')->>'direct_access' is distinct from 'true'
       or public.artales_read_effective_reader_access(u,'33333333-3333-4333-8333-333333333333')->>'direct_access' is distinct from 'true'
       then raise exception 'Mixed elapsed books or prior reversal changed: %',r; end if;
   elsif r->'loss'->>'accepted_at' is distinct from '4' or r->'loss'->>'removed_at' is distinct from '1'
     or r->'loss'->>'book_count' is distinct from '0' then raise exception 'Library loss wrong: %',r; end if;
   select id into task from public.artales_customer_care_tasks where case_id=c;
   if public.artales_record_customer_care_event(a,task,gen_random_uuid(),0,'review_completed','review-close-loss-590',clock_timestamp())->>'kind' is distinct from 'review_completed'
     then raise exception 'Loss care closure failed'; end if;
 end loop;
 raise notice 'PASS: elapsed Library loss, mixed loss after reversal preserves both books, fraud review, no new credits, receipt rollback, replay, no retrospective charge';
end;
$$;
reset role;
drop trigger ci_fail_elapsed_loss_notice on public.artales_inbox_messages;
drop function public.ci_fail_elapsed_loss_notice();
