-- Synthetic only; original grants commit before cancellation. Two real
-- purchase sources: first 5 AT, spend 4; second 5 AT, spend 1+1 on membership.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5700000-0000-4000-8000-000000000001','reader',true,now(),'ci-mixed-paid@example.invalid','cs'),
 ('c5700000-0000-4000-8000-000000000002','reader',true,now(),'ci-mixed-conflict@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid; o1 uuid;o2 uuid;c uuid;f uuid;r jsonb;d jsonb;
begin
 for u in select id from public.profiles where id in('c5700000-0000-4000-8000-000000000001','c5700000-0000-4000-8000-000000000002') order by id loop
   r:=public.artales_create_manual_qr_order(u,'c2e3c-first-'||u,'credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o1:=(r->>'order_id')::uuid;
   perform public.artales_fulfill_verified_payment(o1,'manual_qr','c2e3c-first-'||u,500,'EUR',a);
   r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
   if r->>'code' is distinct from 'activated' then raise exception 'First membership fixture: %',r; end if;
   perform public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
   r:=public.artales_create_manual_qr_order(u,'c2e3c-second-'||u,'credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o2:=(r->>'order_id')::uuid;
   perform public.artales_fulfill_verified_payment(o2,'manual_qr','c2e3c-second-'||u,500,'EUR',a);
   r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
   if r->>'code' is distinct from 'activated' then raise exception 'Mixed membership fixture: %',r; end if;
   r:=public.artales_open_economic_correction(o2,a,'payment_failure');c:=(r->>'case_id')::uuid;
   r:=public.artales_publish_reconciliation_offer(a,c,'review-mixed-return-570');f:=(r->>'offer_id')::uuid;
   d:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
   if f is null or d->>'membership_return_at' is distinct from '1' or d->>'membership_unwind_eligible' is distinct from 'true'
     or d->>'held_at' is distinct from '4' or d->>'consumed_at' is distinct from '1'
     or public.artales_confirm_membership_unwind(a,c,f,'review-mixed-return-570')->>'code' is distinct from 'consent_required'
     or public.artales_choose_reconciliation(u,f,'unwind_review')->>'choice' is distinct from 'unwind_review'
     then raise exception 'Mixed offer, quote or consent failed: %',d; end if;
   if u='c5700000-0000-4000-8000-000000000002'::uuid then
     perform public.artales_open_economic_correction(o1,a,'payment_failure');
     if public.artales_confirm_membership_unwind(a,c,f,'review-mixed-return-570')->>'code' is distinct from 'stale_offer'
       then raise exception 'New source dispute did not invalidate consent'; end if;
     if exists(select 1 from artales_economic_private.at_allocation_returns where user_id=u) then raise exception 'Stale offer returned value'; end if;
   end if;
 end loop;
end;
$$;
reset role;
create function public.ci_fail_mixed_return_notice() returns trigger language plpgsql as $$
begin
 if new.user_id='c5700000-0000-4000-8000-000000000001'::uuid and new.delivery_key like 'care:membership-cancel:%'
   and current_setting('artales.ci.fail_mixed_return',true)='yes'
 then raise exception 'CI mixed return notice failure' using errcode='23514'; end if;
 return new;
end;
$$;
create trigger ci_fail_mixed_return_notice before insert on public.artales_inbox_messages for each row execute function public.ci_fail_mixed_return_notice();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5700000-0000-4000-8000-000000000001';
 o1 uuid;o2 uuid;e1 uuid;e2 uuid;c uuid;c1 uuid;f uuid;mu uuid;rt artales_economic_private.at_allocation_returns%rowtype;
 r jsonb;d jsonb;before_wallet jsonb;original_grants jsonb;original_allocations jsonb;
begin
 select id,case_id into strict f,c from artales_economic_private.reconciliation_offers where user_id=u;
 select order_id,emission_id into strict o2,e2 from public.artales_economic_correction_cases where id=c;
 select id,(metadata->'economic_fulfillment_v1'->>'emission_id')::uuid into strict o1,e1 from public.orders where user_id=u and id<>o2;
 select jsonb_agg(to_jsonb(x) order by x.id) into original_grants from public.reader_entitlements x where user_id=u;
 select jsonb_agg(to_jsonb(x) order by x.debit_id,x.emission_id) into original_allocations from artales_economic_private.at_allocations x where user_id=u and emission_id=e1;
 before_wallet:=public.artales_read_wallet_totals(u);
 perform set_config('artales.ci.fail_mixed_return','yes',true);
 begin
   perform public.artales_confirm_membership_unwind(a,c,f,'review-mixed-return-570');
   raise exception 'Expected mixed return notice failure';
 exception when check_violation then
   if sqlerrm<>'CI mixed return notice failure' then raise; end if;
 end;
 if public.artales_read_wallet_totals(u) is distinct from before_wallet or artales_economic_private.emission_remaining(e1,u)<>0
   or exists(select 1 from artales_economic_private.at_allocation_returns where user_id=u)
   or exists(select 1 from artales_economic_private.reconciliation_membership_unwinds where case_id=c) then raise exception 'Partial mixed cancellation committed'; end if;
 perform set_config('artales.ci.fail_mixed_return','no',true);
 r:=public.artales_confirm_membership_unwind(a,c,f,'review-mixed-return-570');mu:=(r->>'unwind_id')::uuid;
 select * into strict rt from artales_economic_private.at_allocation_returns where unwind_id=mu;
 if r->>'code' is distinct from 'membership_cancelled' or r->>'returned_at' is distinct from '1'
   or r->>'removed_at' is distinct from '4' or r->>'removed_unlocks' is distinct from '2'
   or rt.emission_id<>e1 or rt.quantity<>1
   or exists(select 1 from artales_economic_private.at_emissions where emission_id=rt.credit_id)
   or artales_economic_private.emission_remaining(e1,u)<>1 or artales_economic_private.emission_remaining(e2,u)<>0
   or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '1'
   or public.artales_read_wallet_totals(u)->>'member_unlock_balance' is distinct from '4'
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_entitlements x where user_id=u) is distinct from original_grants
   or (select jsonb_agg(to_jsonb(x) order by x.debit_id,x.emission_id) from artales_economic_private.at_allocations x where user_id=u and emission_id=e1) is distinct from original_allocations
   or public.artales_confirm_membership_unwind(a,c,f,'review-mixed-return-570') is distinct from r
   or public.artales_read_own_reconciliation(u,0)->'offers'->0->'membership_unwind'->>'returned_at' is distinct from '1'
   then raise exception 'Mixed cancellation conservation failed: %',r; end if;
 begin
   insert into public.reader_credit_ledger(user_id,credit_type,amount,source,metadata) values(u,'at_credit',1,'admin_adjustment',
     jsonb_build_object('kind','membership_cancel_at_return','membership_unwind_id',mu,'original_debit_id',rt.debit_id,'original_emission_id',e1));
   raise exception 'Duplicated AT return accepted';
 exception when check_violation then
   if sqlerrm<>'AT return requires exact cancellation evidence' then raise; end if;
 end;
 -- A later failure of the independent paid source includes the returned AT
 -- in the original hold, and excludes the cancelled membership from its
 -- remaining economic claims. The historical allocation is not erased.
 r:=public.artales_open_economic_correction(o1,a,'payment_failure');c1:=(r->>'case_id')::uuid;
 d:=public.artales_read_economic_correction(c1,a);
 if d->>'held_at' is distinct from '1' or d->>'remaining_at' is distinct from '1'
   or jsonb_array_length(d->'allocations')<>2 or jsonb_array_length(d->'returned_allocations')<>1
   or d->'returned_allocations'->0->>'quantity' is distinct from '1'
   or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '0'
   then raise exception 'Returned source dispute lost conservation: %',d; end if;
 r:=public.artales_publish_reconciliation_offer(a,c1,'review-return-source-570');
 if r->>'ok' is distinct from 'true' or public.artales_read_admin_reconciliation(a,c1)->'offer'->>'consumed_at' is distinct from '4'
   then raise exception 'Later source offer miscounted cancelled grant: %',r; end if;
 raise notice 'PASS: mixed paid membership exact return, original-source conservation, stale consent on second dispute, rollback, replay, later hold and immutable history';
end;
$$;
reset role;
drop trigger ci_fail_mixed_return_notice on public.artales_inbox_messages;
drop function public.ci_fail_mixed_return_notice();
