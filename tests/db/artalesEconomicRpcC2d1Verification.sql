-- Disposable only; prove held AT is a subset of ledger total, never a new wallet.
insert into public.profiles(id,role,is_active) values
 ('c2500000-0000-4000-8000-000000000001','reader',true),
 ('c2500000-0000-4000-8000-000000000002','reader',true),
 ('c2500000-0000-4000-8000-000000000003','reader',true);
set role service_role;
do $$
declare
  a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c2500000-0000-4000-8000-000000000001';
  w uuid:='22222222-2222-4222-8222-222222222222';
  w2 uuid:='33333333-3333-4333-8333-333333333333';
  o uuid; c uuid; emission uuid; membership_debit uuid; member_debit uuid;
  r jsonb; s jsonb; dossier jsonb; v_case_before jsonb; v_order_before jsonb;
begin
  r:=public.artales_create_manual_qr_order(u,'c2d-hold-test','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','c2d-hold-proof',500,'EUR',a);
  emission:=(r->>'emission_id')::uuid;
  r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,'c2520000-0000-4000-8000-000000000001');
  membership_debit:=(r->>'debit_id')::uuid;
  s:=public.use_member_online_unlock(u,w);
  member_debit:=(s->>'debit_id')::uuid;
  if r->>'code' is distinct from 'activated' or s->>'code' is distinct from 'member_unlock_used' then raise exception 'C2d fixture benefits failed: % %',r,s; end if;
  insert into public.reader_credit_ledger(user_id,amount,source) values(u,4,'promo');
  r:=public.artales_open_economic_correction(o,a,'payment_failure');
  c:=(r->>'case_id')::uuid;
  if r->>'code' is distinct from 'review_required' or r->>'emission_id' is distinct from emission::text then
    raise exception 'Failed-payment emission proof missing: %',r; end if;
  select to_jsonb(x) into v_case_before from public.artales_economic_correction_cases x where id=c;
  select to_jsonb(x) into v_order_before from public.orders x where id=o;
  r:=public.artales_read_wallet_totals(u);
  if r->>'at_credit_balance' is distinct from '7' or r->>'held_at_credit' is distinct from '3'
    or r->>'available_at_credit' is distinct from '4' then raise exception 'Hold totals mismatch: %',r; end if;
  dossier:=public.artales_read_economic_correction(c,a);
  if dossier->>'provenance' is distinct from 'allocated' or dossier->>'held_at' is distinct from '3'
    or not coalesce(dossier->'allocations' @> jsonb_build_array(jsonb_build_object('debit_id',membership_debit,'allocated_at',2,
      'member_claims',jsonb_build_array(jsonb_build_object('debit_id',member_debit,'quantity',1)))),false) then
    raise exception 'Correction provenance dossier missing downstream claim: %',dossier; end if;
  if public.artales_gift_reader_credit(u,5,'c2520000-0000-4000-8000-000000000002')->>'code' is distinct from 'not_enough_credit' then
    raise exception 'Held credit spend accepted'; end if;
  if public.artales_gift_reader_credit(u,4,'c2520000-0000-4000-8000-000000000003')->>'code' is distinct from 'credit_gifted'
    or artales_economic_private.emission_remaining(emission,u) is distinct from 3::bigint then
    raise exception 'Unrelated credit unavailable or held source consumed'; end if;
  if public.use_at_credit_online_unlock(u,w2)->>'code' is distinct from 'not_enough_credit'
    or public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,'c2520000-0000-4000-8000-000000000004')->>'code' is distinct from 'not_enough_credit' then
    raise exception 'Paid RPC ignored holds'; end if;
  begin
    insert into public.reader_credit_ledger(user_id,amount,source) values(u,-1,'contribution');
    raise exception 'Direct service debit ignored hold';
  exception when check_violation then
    if sqlerrm<>'Insufficient balance for customer debit' then raise; end if;
  end;
  if public.artales_read_economic_correction(c,u)->>'code' is distinct from 'invalid_actor'
    or public.artales_dismiss_economic_correction(c,u,'review-ref-001')->>'code' is distinct from 'invalid_actor'
    or public.artales_dismiss_economic_correction(c,a,'bad')->>'code' is distinct from 'invalid_resolution_reference' then
    raise exception 'Correction review authority bypass'; end if;
  r:=public.artales_dismiss_economic_correction(c,a,'review-ref-001');
  if r->>'code' is distinct from 'dismissed_after_review' or r->>'held_at_released' is distinct from '3'
    or public.artales_dismiss_economic_correction(c,a,'review-ref-001') is distinct from r
    or public.artales_dismiss_economic_correction(c,a,'review-ref-002')->>'code' is distinct from 'resolution_conflict'
    or (select to_jsonb(x) from public.artales_economic_correction_cases x where id=c) is distinct from v_case_before
    or (select to_jsonb(x) from public.orders x where id=o) is distinct from v_order_before then
    raise exception 'Resolution replay or immutable case/order failed: %',r; end if;
  s:=public.artales_read_wallet_totals(u);
  if s->>'at_credit_balance' is distinct from '3' or s->>'held_at_credit' is distinct from '0' or s->>'available_at_credit' is distinct from '3'
    or public.artales_read_economic_correction(c,a)->>'resolution' is distinct from 'dismissed_after_review'
    or public.artales_open_economic_correction(o,a,'payment_failure')->>'code' is distinct from 'review_required'
    or artales_economic_private.at_held_total(u)<>0 then raise exception 'Dismissed case re-held or changed ledger: %',s; end if;
  if public.artales_gift_reader_credit(u,3,'c2520000-0000-4000-8000-000000000005')->>'code' is distinct from 'credit_gifted' then
    raise exception 'Released AT not spendable'; end if;
  raise notice 'PASS: proven failed-payment hold, unrelated AT spend, membership/allowance dossier, immutable resolution, replay and release';
end;
$$;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c2500000-0000-4000-8000-000000000002';
  v uuid:='c2500000-0000-4000-8000-000000000003';
  o uuid; c uuid; r jsonb;
begin
  r:=public.artales_create_manual_qr_order(u,'c2d-withdrawal-test','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c2d-withdrawal-proof',500,'EUR',a);
  r:=public.artales_open_economic_correction(o,a,'customer_withdrawal');
  c:=(r->>'case_id')::uuid;
  if r->>'code' is distinct from 'review_required' or r->>'review_reason' is distinct from 'withdrawal_policy_review'
    or artales_economic_private.at_held_total(u)<>0
    or public.artales_dismiss_economic_correction(c,a,'review-ref-003')->>'code' is distinct from 'reconciliation_required' then
    raise exception 'Withdrawal policy boundary violated: %',r; end if;
  r:=public.artales_create_manual_qr_order(v,'c2d-fraud-test','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c2d-fraud-proof',500,'EUR',a);
  r:=public.artales_open_economic_correction(o,a,'fraud');
  if r->>'code' is distinct from 'internal_corrected' or artales_economic_private.at_held_total(v)<>0
    or public.artales_read_wallet_totals(v)->>'at_credit_balance' is distinct from '0' then
    raise exception 'Original full correction behavior changed: %',r; end if;
  raise notice 'PASS: withdrawal stays C3 review-only, original full reversal preserved';
end;
$$;
reset role;
