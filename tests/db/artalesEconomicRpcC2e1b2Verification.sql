-- Synthetic accounts: mixed sources, atomic remaining reversal, preserved
-- membership/allowance and books, subsequent dispute of substitute source.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5200000-0000-4000-8000-000000000001','reader',true,now(),'ci-alt@example.invalid','cs'),
 ('c5200000-0000-4000-8000-000000000002','reader',true,now(),'ci-alt-zero@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid:='c5200000-0000-4000-8000-000000000001'; v uuid:='c5200000-0000-4000-8000-000000000002';
 w1 uuid:='22222222-2222-4222-8222-222222222222'; w2 uuid:='33333333-3333-4333-8333-333333333333';
 o uuid; o2 uuid; c uuid; c2 uuid; f uuid; e uuid; e2 uuid; promo uuid; t uuid; q uuid;
 r jsonb; s jsonb; before_grants jsonb; before_allowances jsonb; before_wallet jsonb;
begin
 r:=public.artales_create_manual_qr_order(u,'c2e-alt-original','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 r:=public.artales_fulfill_verified_payment(o,'manual_qr','c2e-alt-original',500,'EUR',a);e:=(r->>'emission_id')::uuid;
 r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,gen_random_uuid());
 if r->>'code' is distinct from 'activated' then raise exception 'Membership fixture failed: %',r; end if;
 r:=public.use_at_credit_online_unlock(u,w1);
 if r->>'code' is distinct from 'credit_unlock_used' then raise exception 'Book fixture failed: %',r; end if;
 r:=public.use_member_online_unlock(u,w2);
 if r->>'code' is distinct from 'member_unlock_used' then raise exception 'Member book fixture failed: %',r; end if;
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 select id into t from public.artales_customer_care_tasks where case_id=c;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-alt-offer-001');f:=(r->>'offer_id')::uuid;
 if f is null then raise exception 'Offer fixture failed: %',r; end if;
 insert into public.reader_credit_ledger(user_id,amount,source) values(u,1,'promo') returning id into promo;
 r:=public.artales_create_manual_qr_order(u,'c2e-alt-new-source','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o2:=(r->>'order_id')::uuid;
 r:=public.artales_fulfill_verified_payment(o2,'manual_qr','c2e-alt-new-source',500,'EUR',a);e2:=(r->>'emission_id')::uuid;
 if public.artales_confirm_reconciliation_credit(a,c,f,'review-alt-001')->>'code' is distinct from 'consent_required'
   or public.artales_confirm_reconciliation_credit(u,c,f,'review-alt-001')->>'code' is distinct from 'invalid_actor'
   or public.artales_choose_reconciliation(u,f,'alternative_at')->>'choice' is distinct from 'alternative_at' then raise exception 'Consent or actor boundary failed'; end if;
 select jsonb_agg(to_jsonb(x) order by x.id) into before_grants from public.reader_entitlements x where user_id=u;
 select jsonb_agg(to_jsonb(x) order by x.id) into before_allowances from public.reader_member_unlock_ledger x where user_id=u;
 before_wallet:=public.artales_read_wallet_totals(u);
 begin
   insert into public.reader_credit_ledger(user_id,amount,source,metadata) values(u,-1,'admin_adjustment',jsonb_build_object('kind','reconciliation_at_spend'));
   raise exception 'Forged debit accepted';
 exception when check_violation then
   if sqlerrm<>'Alternative credit debit requires exact settlement evidence' then raise; end if;
 end;
 r:=public.artales_confirm_reconciliation_credit(a,c,f,'review-alt-001');q:=(r->>'followup_id')::uuid;
 if r->>'code' is distinct from 'credit_confirmed' or r->>'settled_at_credit' is distinct from '3' or r->>'removed_at' is distinct from '2'
   or public.artales_confirm_reconciliation_credit(a,c,f,'review-alt-001') is distinct from r
   or public.artales_confirm_reconciliation_credit(a,c,f,'review-alt-002')->>'code' is distinct from 'followup_conflict'
   or public.artales_read_wallet_totals(u)->>'available_at_credit' is distinct from '3'
   or public.artales_read_wallet_totals(u)->>'held_at_credit' is distinct from '0'
   or public.artales_read_wallet_totals(u)->>'gifted_at' is distinct from before_wallet->>'gifted_at'
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_entitlements x where user_id=u) is distinct from before_grants
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_member_unlock_ledger x where user_id=u) is distinct from before_allowances
   or artales_economic_private.emission_remaining(e,u)<>0 or artales_economic_private.emission_remaining(e2,u)<>3
   or (select sum(quantity) from artales_economic_private.credit_funding_edges(q) where source_emission_id=promo)<>1
   or (select sum(quantity) from artales_economic_private.credit_funding_edges(q) where source_emission_id=e2)<>2
   or (select count(distinct original_debit_id) from artales_economic_private.credit_funding_edges(q))<>2
   or public.artales_read_customer_care(a,t)->>'economic_closed' is distinct from 'true'
   or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:credit:'||q)<>1
   then raise exception 'Atomic alternative funding or exact lineage failed: %',r; end if;
 s:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
 if s->>'status' is distinct from 'closed' or s->'credit_followup'->>'settled_at_credit' is distinct from '3' then raise exception 'Customer receipt missing'; end if;
 r:=public.artales_open_economic_correction(o2,a,'payment_failure');c2:=(r->>'case_id')::uuid;
 s:=public.artales_read_reconciliation_dependencies(a,c2);
 if (select sum((x->>'quantity')::bigint) from jsonb_array_elements(s->'links') x)<>2
   or public.artales_publish_reconciliation_offer(a,c2,'review-alt-recursive')->>'code' is distinct from 'review_required'
   or public.artales_read_reconciliation_dependencies(v,c2)->>'ok' is distinct from 'false' then raise exception 'Later source dispute lost provenance or offered recursive settlement: %',s; end if;

 -- All original AT consumed: no fake zero-value reversal. Competing old
 -- settlement paths must be blocked by the credit event.
 r:=public.artales_create_manual_qr_order(v,'c2e-alt-zero-hold','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
 perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e-alt-zero-hold',500,'EUR',a);
 perform public.activate_reader_membership_with_credits(v,'basic',2,2,0,false,gen_random_uuid());
 perform public.activate_reader_membership_with_credits(v,'basic',2,2,0,false,gen_random_uuid());
 perform public.use_at_credit_online_unlock(v,w1);
 r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
 r:=public.artales_publish_reconciliation_offer(a,c,'review-alt-zero-offer');f:=(r->>'offer_id')::uuid;
 if f is null then raise exception 'Zero remainder offer missing: %',r; end if;
 insert into public.reader_credit_ledger(user_id,amount,source) values(v,5,'promo');
 if public.artales_choose_reconciliation(v,f,'alternative_at')->>'choice' is distinct from 'alternative_at' then raise exception 'Zero remainder choice failed'; end if;
 -- A competing ordinary spend reduces available funding after consent.
 perform public.use_at_credit_online_unlock(v,w2);
 before_wallet:=public.artales_read_wallet_totals(v);
 if public.artales_confirm_reconciliation_credit(a,c,f,'review-alt-zero')->>'code' is distinct from 'insufficient_available_at'
   or public.artales_read_wallet_totals(v) is distinct from before_wallet
   or exists(select 1 from artales_economic_private.reconciliation_credit_followups where case_id=c) then raise exception 'Insufficient credit changed wallet'; end if;
 insert into public.reader_credit_ledger(user_id,amount,source) values(v,1,'bonus');
 r:=public.artales_confirm_reconciliation_credit(a,c,f,'review-alt-zero');
 if r->>'code' is distinct from 'credit_confirmed' or r->>'removed_at' is distinct from '0'
   or exists(select 1 from public.artales_economic_correction_resolutions where case_id=c)
   or public.artales_read_economic_correction(c,a)->>'can_replace' is distinct from 'false' then raise exception 'Zero remainder settlement failed: %',r; end if;
 begin
   perform public.artales_dismiss_economic_correction(c,a,'review-alt-invalid');
   raise exception 'Legacy dismissal bypass accepted';
 exception when check_violation then
   if sqlerrm<>'Correction already has alternative credit settlement' then raise; end if;
 end;
 raise notice 'PASS: alternative AT consent, exact atomic debit and remainder, source-to-claim links, later dispute review, zero remainder, insufficient balance, replay and preserved access';
end;
$$;
reset role;
