-- Synthetic only; all decisions record intent, not financial settlement.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5100000-0000-4000-8000-000000000001','reader',true,now(),'ci-offer@example.invalid','cs'),
 ('c5100000-0000-4000-8000-000000000002','reader',true,now(),'ci-other-offer@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid:='c5100000-0000-4000-8000-000000000001'; v uuid:='c5100000-0000-4000-8000-000000000002';
 w uuid:='22222222-2222-4222-8222-222222222222'; o uuid; c uuid; f uuid; f2 uuid; t uuid;
 r jsonb; s jsonb; x jsonb; before_wallet jsonb;
begin
 r:=public.artales_create_manual_qr_order(u,'c2e1-offer','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e1-original',500,'EUR',a);
 r:=public.use_at_credit_online_unlock(u,w);
 if r->>'code' is distinct from 'credit_unlock_used' then raise exception 'Expected paid book: %',r; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 select id into t from public.artales_customer_care_tasks where case_id=c;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-offer-001');f:=(r->>'offer_id')::uuid;
 if f is null or public.artales_publish_reconciliation_offer(a,c,'review-offer-001') is distinct from r
  or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:offer:'||f)<>1 then raise exception 'Offer creation/delivery/replay failed: %',r; end if;
 s:=public.artales_read_own_reconciliation(u,0);x:=s->'offers'->0;
 if s->>'pending' is distinct from '1' or x->>'held_at' is distinct from '4' or x->>'consumed_at' is distinct from '1'
  or x->>'replacement_minor' is distinct from '500' or x->>'books' is distinct from '1'
  or x?'allocations' or x?'review_ref' or public.artales_read_own_reconciliation(v,0)->>'total' is distinct from '0'
  or public.artales_choose_reconciliation(v,f,'unwind_review')->>'code' is distinct from 'offer_unavailable'
  or public.artales_publish_reconciliation_offer(u,c,'review-offer-002')->>'code' is distinct from 'invalid_actor'
  then raise exception 'Offer evidence or recipient scope failed: %',s; end if;
 if public.artales_choose_reconciliation(u,f,'alternative_at')->>'code' is distinct from 'insufficient_available_at' then raise exception 'Unavailable AT accepted'; end if;
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,3,'promo');
 before_wallet:=public.artales_read_wallet_totals(u);
 r:=public.artales_choose_reconciliation(u,f,'alternative_at');
 if r->>'choice' is distinct from 'alternative_at' or r->>'economic_effect' is distinct from 'none'
   or public.artales_choose_reconciliation(u,f,'alternative_at') is distinct from r
   or public.artales_choose_reconciliation(u,f,'replacement_payment')->>'code' is distinct from 'choice_conflict'
   or public.artales_read_wallet_totals(u) is distinct from before_wallet
   or public.artales_read_own_reconciliation(u,0)->>'pending' is distinct from '0'
   or public.artales_read_customer_care(a,t)->>'customer_choice' is distinct from 'alternative_at'
   then raise exception 'Choice/replay/no-effect boundary failed: %',r; end if;
 -- A reviewed remainder reversal changes the offer terms, never silently
 -- extends the original consent. New version quotes only consumed value.
 r:=public.artales_settle_economic_correction(c,a,'remaining_reversed','review-reverse-510',null,null,null);
 if r->>'unsettled_at_credit' is distinct from '1' then raise exception 'Expected partial reversal: %',r; end if;
 if public.artales_read_own_reconciliation(u,0)->'offers'->0->>'status' is distinct from 'stale' then raise exception 'Old offer still current'; end if;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-offer-003');f2:=(r->>'offer_id')::uuid;
 x:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
 if f2 is null or f2=f or x->>'version' is distinct from '2' or x->>'replacement_minor' is distinct from '100'
  or x->>'reversed_at' is distinct from '4' or x->>'choice' is not null then raise exception 'New exact partial offer failed: % %',r,x; end if;
 begin
  insert into artales_economic_private.reconciliation_choices(offer_id,user_id,choice,accepted_snapshot)
    select id,user_id,'unwind_review','{}'::jsonb from artales_economic_private.reconciliation_offers where id=f2;
  raise exception 'Forged consent snapshot accepted';
 exception when check_violation then
  if sqlerrm not like 'Reconciliation choice rejected:%' then raise; end if;
 end;
 r:=public.artales_choose_reconciliation(u,f2,'replacement_payment');
 if r->>'choice' is distinct from 'replacement_payment' or public.artales_read_admin_reconciliation(a,c)->'offer'->>'choice' is distinct from 'replacement_payment'
   or public.artales_read_admin_reconciliation(v,c)->>'ok' is distinct from 'false'
   then raise exception 'Replacement intent not recorded'; end if;
 raise notice 'PASS: immutable scoped offer, insufficient/available credit, no economic effect, stale terms, exact partial quote, admin choice evidence';
end;
$$;
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub','c5100000-0000-4000-8000-000000000001',false);
do $$
begin
 if not exists(select 1 from public.artales_inbox_messages where delivery_key like 'care:offer:%' and destination='reconciliation') then raise exception 'Own offer notification missing'; end if;
 begin
  perform public.artales_read_own_reconciliation('c5100000-0000-4000-8000-000000000002',0);
  raise exception 'Direct customer RPC exposure';
 exception when insufficient_privilege then null;
 end;
end;
$$;
reset role;
