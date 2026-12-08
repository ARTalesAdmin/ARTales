-- Synthetic only. Commit original funded grants before cancellation so
-- the original deferred issuance proof observes its original active grant.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5500000-0000-4000-8000-000000000001','reader',true,now(),'ci-book-unwind@example.invalid','cs'),
 ('c5500000-0000-4000-8000-000000000002','reader',true,now(),'ci-member-unwind@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5500000-0000-4000-8000-000000000001';
 v uuid:='c5500000-0000-4000-8000-000000000002';
 w uuid:='22222222-2222-4222-8222-222222222222';w2 uuid:='33333333-3333-4333-8333-333333333333';
 o uuid;c uuid;r jsonb;f uuid;
begin
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo');
 perform public.use_at_credit_online_unlock(u,w2);
 r:=public.artales_create_manual_qr_order(u,'c2e3a-book','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3a-book-original',500,'EUR',a);
 r:=public.use_at_credit_online_unlock(u,w);
 if r->>'code' is distinct from 'credit_unlock_used' then raise exception 'Book fixture failed: %',r; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-book-offer');f:=(r->>'offer_id')::uuid;
 if f is null then raise exception 'Book offer fixture failed: %',r; end if;
 if public.artales_confirm_book_unwind(a,c,f,'review-book-cancel')->>'code' is distinct from 'consent_required'
  or public.artales_confirm_book_unwind(v,c,f,'review-book-cancel')->>'code' is distinct from 'invalid_actor'
  then raise exception 'Cancellation accepted without consent or valid actor'; end if;
 if public.artales_choose_reconciliation(u,f,'unwind_review')->>'choice' is distinct from 'unwind_review' then raise exception 'Cancellation consent failed'; end if;
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,2,'promo');
 r:=public.artales_create_manual_qr_order(v,'c2e3a-member','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3a-member-original',500,'EUR',a);
 r:=public.activate_reader_membership_with_credits(v,'basic',2,2,0,false,gen_random_uuid());
 if r->>'code' is distinct from 'activated' then raise exception 'Member fixture failed: %',r; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-member-offer');f:=(r->>'offer_id')::uuid;
 if public.artales_choose_reconciliation(v,f,'unwind_review')->>'choice' is distinct from 'unwind_review'
  or public.artales_confirm_book_unwind(a,c,f,'review-member-cancel')->>'code' is distinct from 'manual_benefit_review'
  then raise exception 'Membership was not isolated from direct book path'; end if;
end;
$$;
-- Force Inbox failure to prove the whole cancellation/remainder rolls back.
reset role;
create function public.ci_fail_book_cancel_notice() returns trigger language plpgsql as $$
begin
 if new.user_id='c5500000-0000-4000-8000-000000000001'::uuid and new.delivery_key like 'care:book-cancel:%'
   and current_setting('artales.ci.fail_book_cancel',true)='yes'
 then raise exception 'CI book cancellation notice failure' using errcode='23514'; end if;
 return new;
end;
$$;
create trigger ci_fail_book_cancel_notice before insert on public.artales_inbox_messages for each row execute function public.ci_fail_book_cancel_notice();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5500000-0000-4000-8000-000000000001';
 w uuid:='22222222-2222-4222-8222-222222222222';w2 uuid:='33333333-3333-4333-8333-333333333333';
 c uuid; f uuid; t uuid; bu uuid; old_debit uuid; r jsonb; s jsonb; before_wallet jsonb; grant_before jsonb; independent_before jsonb;
begin
 select id,case_id into strict f,c from artales_economic_private.reconciliation_offers where user_id=u;
 select id into t from public.artales_customer_care_tasks where case_id=c;
 select to_jsonb(e),(e.metadata->'economic_funding_v1'->>'debit_id')::uuid into grant_before,old_debit
   from public.reader_entitlements e where user_id=u and work_id=w and is_active;
 select to_jsonb(e) into independent_before from public.reader_entitlements e where user_id=u and work_id=w2 and is_active;
 before_wallet:=public.artales_read_wallet_totals(u);
 perform set_config('artales.ci.fail_book_cancel','yes',true);
 begin
   perform public.artales_confirm_book_unwind(a,c,f,'review-book-cancel');
   raise exception 'Expected cancellation notice failure';
 exception when check_violation then
   if sqlerrm<>'CI book cancellation notice failure' then raise; end if;
 end;
 if public.artales_read_wallet_totals(u) is distinct from before_wallet
  or exists(select 1 from artales_economic_private.reconciliation_book_unwinds where case_id=c)
  or exists(select 1 from public.artales_economic_correction_resolutions where case_id=c)
  or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'true'
  then raise exception 'Cancellation partially committed'; end if;
 perform set_config('artales.ci.fail_book_cancel','no',true);
 r:=public.artales_confirm_book_unwind(a,c,f,'review-book-cancel');bu:=(r->>'unwind_id')::uuid;
 if r->>'code' is distinct from 'books_cancelled' or r->>'book_count' is distinct from '1' or r->>'removed_at' is distinct from '4'
  or public.artales_confirm_book_unwind(a,c,f,'review-book-cancel') is distinct from r
  or public.artales_confirm_book_unwind(a,c,f,'review-book-conflict')->>'code' is distinct from 'unwind_conflict'
  or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '2'
  or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'false'
  or public.artales_read_effective_reader_access(u,w2)->>'direct_access' is distinct from 'true'
  or (select to_jsonb(e) from public.reader_entitlements e where user_id=u and work_id=w2 and is_active) is distinct from independent_before
  or (select grants->0 from artales_economic_private.reconciliation_book_unwinds where id=bu) is distinct from grant_before
  or not exists(select 1 from public.reader_credit_ledger where id=old_debit and amount=-1)
  or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:book-cancel:'||bu)<>1
  then raise exception 'Exact book cancellation/independent purchase/immutable proof failed: %',r; end if;
 s:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
 if s->>'status' is distinct from 'closed' or s->'book_unwind'->>'book_count' is distinct from '1'
  or public.artales_read_customer_care(a,t)->>'economic_closed' is distinct from 'true'
  or public.artales_read_economic_correction(c,a)->>'can_replace' is distinct from 'false'
  then raise exception 'Cancellation closure projection failed: %',s; end if;
 r:=public.use_at_credit_online_unlock(u,w);
 if r->>'code' is distinct from 'credit_unlock_used' or r->>'debit_id'=old_debit::text
  or public.artales_read_effective_reader_access(u,w)->>'direct_access' is distinct from 'true'
  or public.artales_read_own_reconciliation(u,0)->'offers'->0->>'status' is distinct from 'closed'
  or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '1'
  then raise exception 'Independent repurchase failed: %',r; end if;
 raise notice 'PASS: exact consented book cancellation, no debt, other purchases retained, atomic notice, immutable evidence and independent repurchase';
end;
$$;
reset role;
drop trigger ci_fail_book_cancel_notice on public.artales_inbox_messages;
drop function public.ci_fail_book_cancel_notice();
