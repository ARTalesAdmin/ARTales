-- Synthetic data only. No live payments, no entitlement revocation.
insert into public.profiles(id,role,is_active) values
 ('c2600000-0000-4000-8000-000000000001','reader',true),
 ('c2600000-0000-4000-8000-000000000002','reader',true),
 ('c2600000-0000-4000-8000-000000000003','reader',true),
 ('c2600000-0000-4000-8000-000000000004','reader',true),
 ('c2600000-0000-4000-8000-000000000005','reader',true);
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c2600000-0000-4000-8000-000000000001';
  v uuid:='c2600000-0000-4000-8000-000000000002';
  x uuid:='c2600000-0000-4000-8000-000000000003';
  y uuid:='c2600000-0000-4000-8000-000000000004';
  z uuid:='c2600000-0000-4000-8000-000000000005';
  w uuid:='22222222-2222-4222-8222-222222222222';
  p1 text:='manual_qr_sha256:'||repeat('a',64);
  p2 text:='manual_qr_sha256:'||repeat('b',64);
  p3 text:='manual_qr_sha256:'||repeat('c',64);
  o uuid; o2 uuid; c uuid; c2 uuid; e uuid; claim uuid;
  r jsonb; s jsonb; before_order jsonb; before_case jsonb; before_grant jsonb;
begin
  r:=public.artales_create_manual_qr_order(u,'c2d2-replace','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr',p1,500,'EUR',a);e:=(r->>'emission_id')::uuid;
  r:=public.use_at_credit_online_unlock(u,w);claim:=(r->>'entitlement_id')::uuid;
  r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
  select to_jsonb(q) into before_order from public.orders q where id=o;
  select to_jsonb(q) into before_case from public.artales_economic_correction_cases q where id=c;
  select to_jsonb(q) into before_grant from public.reader_entitlements q where id=claim;
  if public.artales_settle_economic_correction(c,a,'replacement_verified','review-replace-001',p1,500,'EUR')->>'code' is distinct from 'payment_identity_conflict'
    or public.artales_settle_economic_correction(c,a,'replacement_verified','review-replace-001',p2,499,'EUR')->>'code' is distinct from 'payment_terms_mismatch'
    or public.artales_settle_economic_correction(c,u,'replacement_verified','review-replace-001',p2,500,'EUR')->>'code' is distinct from 'invalid_actor' then
    raise exception 'Replacement validation failed'; end if;
  r:=public.artales_settle_economic_correction(c,a,'replacement_verified','review-replace-001',p2,500,'EUR');
  if r->>'code' is distinct from 'replacement_verified' or r->>'held_at_released' is distinct from '4'
    or public.artales_settle_economic_correction(c,a,'replacement_verified','review-replace-001',p2,500,'EUR') is distinct from r
    or public.artales_dismiss_economic_correction(c,a,'review-replace-001')->>'code' is distinct from 'resolution_conflict'
    or public.artales_settle_economic_correction(c,a,'remaining_reversed','review-reverse-001',null,null,null)->>'code' is distinct from 'resolution_conflict'
    or artales_economic_private.at_held_total(u)<>0
    or (select sum(amount) from public.reader_credit_ledger where user_id=u and credit_type='at_credit')<>4
    or (select to_jsonb(q) from public.orders q where id=o) is distinct from before_order
    or (select to_jsonb(q) from public.artales_economic_correction_cases q where id=c) is distinct from before_case
    or (select to_jsonb(q) from public.reader_entitlements q where id=claim) is distinct from before_grant then
    raise exception 'Replacement changed original economic facts: %',r; end if;
  r:=public.artales_create_manual_qr_order(v,'c2d2-cross-original','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o2:=(r->>'order_id')::uuid;
  if public.artales_fulfill_verified_payment(o2,'manual_qr',p2,500,'EUR',a)->>'code' is distinct from 'payment_identity_conflict'
    or exists(select 1 from public.reader_credit_ledger where user_id=v) then raise exception 'Replacement identity reused for order'; end if;
  r:=public.artales_fulfill_verified_payment(o2,'manual_qr',p3,500,'EUR',a);
  if r->>'code' is distinct from 'fulfilled' then raise exception 'Order retry failed: %',r; end if;
  r:=public.artales_open_economic_correction(o2,a,'payment_failure');c2:=(r->>'case_id')::uuid;
  if public.artales_settle_economic_correction(c2,a,'replacement_verified','review-replace-002',p2,500,'EUR')->>'code' is distinct from 'payment_identity_conflict'
    or public.artales_settle_economic_correction(c2,a,'replacement_verified','review-replace-002',p1,500,'EUR')->>'code' is distinct from 'payment_identity_conflict'
    or artales_economic_private.at_held_total(v)<>5 then raise exception 'Cross-case identity reused or hold released'; end if;
  r:=public.artales_settle_economic_correction(c2,a,'remaining_reversed','review-reverse-002',null,null,null);
  if r->>'code' is distinct from 'remaining_reversed' or r->>'unsettled_at_credit' is distinct from '0'
    or r->>'reversed_at_credit' is distinct from '5' or public.artales_read_wallet_totals(v)->>'at_credit_balance' is distinct from '0' then
    raise exception 'Full remaining reversal failed: %',r; end if;

  r:=public.artales_create_manual_qr_order(x,'c2d2-partial','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','c2d2-partial-original',500,'EUR',a);e:=(r->>'emission_id')::uuid;
  r:=public.use_at_credit_online_unlock(x,w);claim:=(r->>'entitlement_id')::uuid;
  select to_jsonb(q) into before_grant from public.reader_entitlements q where id=claim;
  insert into public.reader_credit_ledger(user_id,amount,source) values(x,7,'promo');
  r:=public.artales_open_economic_correction(o,a,'fraud');c:=(r->>'case_id')::uuid;
  r:=public.artales_settle_economic_correction(c,a,'remaining_reversed','review-reverse-003',null,null,null);
  s:=public.artales_read_economic_correction(c,a);
  if r->>'reversed_at_credit' is distinct from '4' or r->>'unsettled_at_credit' is distinct from '1'
    or s->>'unsettled_at_credit' is distinct from '1' or s->>'remaining_at' is distinct from '0'
    or public.artales_settle_economic_correction(c,a,'remaining_reversed','review-reverse-003',null,null,null) is distinct from r
    or artales_economic_private.at_held_total(x)<>0
    or public.artales_read_wallet_totals(x)->>'available_at_credit' is distinct from '7'
    or (select to_jsonb(q) from public.reader_entitlements q where id=claim) is distinct from before_grant then
    raise exception 'Partial reversal touched unrelated value or erased unresolved consumption: % %',r,s; end if;

  r:=public.artales_create_manual_qr_order(y,'c2d2-orphan','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c2d2-orphan-original',500,'EUR',a);
  r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
  begin
    insert into public.artales_economic_correction_resolutions(case_id,actor_id,decision,review_reference,held_at_released,reversal_id,reversed_at_credit,unsettled_at_credit)
      values(c,a,'remaining_reversed','review-orphan-001',0,gen_random_uuid(),5,0);
    set constraints artales_remaining_reversal_integrity immediate;
    raise exception 'Orphan resolution accepted';
  exception when check_violation then
    if sqlerrm<>'Resolution lacks exact compensating debit' then raise; end if;
  end;
  if artales_economic_private.at_held_total(y)<>5 or exists(select 1 from public.artales_economic_correction_resolutions where case_id=c) then
    raise exception 'Orphan resolution survived rollback'; end if;
  -- No fabricated payment proof for a withdrawal and no automatic legal decision.
  r:=public.artales_create_manual_qr_order(z,'c2d2-withdrawal','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
  perform public.artales_fulfill_verified_payment(o,'manual_qr','c2d2-withdrawal-original',500,'EUR',a);
  r:=public.artales_open_economic_correction(o,a,'customer_withdrawal');c:=(r->>'case_id')::uuid;
  if public.artales_settle_economic_correction(c,a,'remaining_reversed','review-withdraw-001',null,null,null)->>'code' is distinct from 'reconciliation_required'
    or public.artales_read_wallet_totals(z)->>'available_at_credit' is distinct from '5' then raise exception 'Withdrawal boundary violated'; end if;
  set constraints all immediate;
  raise notice 'PASS: replacement uniqueness both directions, original facts, exact full/partial reversal, unresolved consumption, orphan rollback, withdrawal and replay';
end;
$$;
reset role;
-- Identity reservation and ledger truth independently reconcile.
do $$
begin
  if exists(select 1 from public.orders o where o.provider is not null and o.provider_payment_id is not null
    and not exists(select 1 from artales_economic_private.payment_identity_registry p where p.provider=o.provider
      and p.fingerprint=encode(sha256(convert_to(o.provider_payment_id,'UTF8')),'hex') and p.order_id=o.id and p.resolution_id is null))
    or exists(select 1 from public.artales_economic_correction_resolutions r where r.decision='replacement_verified'
      and not exists(select 1 from artales_economic_private.payment_identity_registry p where p.provider='manual_qr'
        and p.fingerprint=encode(sha256(convert_to(r.replacement_payment_id,'UTF8')),'hex') and p.resolution_id=r.id))
  then raise exception 'Payment identity registry reconciliation failed'; end if;
  raise notice 'PASS: original/replacement identity registry independently reconciled';
end;
$$;
