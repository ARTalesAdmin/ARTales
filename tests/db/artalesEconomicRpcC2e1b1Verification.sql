-- Reuse the synthetic C2e.1a partial-reversal case, whose current
-- customer choice explicitly requests a one-euro replacement payment.
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid:='c5100000-0000-4000-8000-000000000001'; v uuid:='c5100000-0000-4000-8000-000000000002';
 f uuid; c uuid; t uuid; o uuid; o2 uuid; original uuid; r jsonb; s jsonb;
 wallet jsonb; case_before jsonb; resolution_before jsonb; order_before jsonb; grants_before jsonb;
 pid text:='manual_qr_sha256:'||repeat('d',64);
begin
 select id,case_id into strict f,c from artales_economic_private.reconciliation_offers where user_id=u and version=2;
 select order_id into strict o from public.artales_economic_correction_cases where id=c;
 select id into strict original from public.artales_economic_correction_resolutions where case_id=c;
 select id into strict t from public.artales_customer_care_tasks where case_id=c;
 select to_jsonb(x) into case_before from public.artales_economic_correction_cases x where id=c;
 select to_jsonb(x) into resolution_before from public.artales_economic_correction_resolutions x where id=original;
 select to_jsonb(x) into order_before from public.orders x where id=o;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) into grants_before from public.reader_entitlements x where user_id=u;
 wallet:=public.artales_read_wallet_totals(u);
 if public.artales_confirm_reconciliation_payment(a,c,f,'review-payment-001',pid,500,'EUR')->>'code' is distinct from 'payment_terms_mismatch'
   or public.artales_confirm_reconciliation_payment(a,c,f,'review-payment-001',pid,100,'CZK')->>'code' is distinct from 'payment_terms_mismatch'
   or public.artales_confirm_reconciliation_payment(u,c,f,'review-payment-001',pid,100,'EUR')->>'code' is distinct from 'invalid_actor'
   then raise exception 'Exact partial payment boundary failed'; end if;
 -- An original payment identity is reserved globally, even for another user.
 r:=public.artales_create_manual_qr_order(v,'c2e1b-reused-identity','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o2:=(r->>'order_id')::uuid;
 r:=public.artales_fulfill_verified_payment(o2,'manual_qr','manual_qr_sha256:'||repeat('e',64),500,'EUR',a);
 if r->>'code' is distinct from 'fulfilled' then raise exception 'Identity fixture failed: %',r; end if;
 if public.artales_confirm_reconciliation_payment(a,c,f,'review-payment-001','manual_qr_sha256:'||repeat('e',64),100,'EUR')->>'code' is distinct from 'payment_identity_conflict'
   or exists(select 1 from artales_economic_private.reconciliation_payment_followups where case_id=c) then raise exception 'Reused identity changed case'; end if;
 begin
   insert into artales_economic_private.reconciliation_payment_followups(case_id,original_resolution_id,offer_id,actor_id,review_ref,payment_id,amount_minor,currency,settled_at_credit)
   values(c,original,f,a,'review-forged-001',pid,500,'EUR',1);
   raise exception 'Forged direct payment accepted';
 exception when check_violation then
   if sqlerrm<>'Payment follow-up rejected: payment_terms_mismatch' then raise; end if;
 end;
 r:=public.artales_confirm_reconciliation_payment(a,c,f,'review-payment-001',pid,100,'EUR');
 if r->>'code' is distinct from 'replacement_confirmed' or r->>'new_at' is distinct from '0'
   or r->>'settled_at_credit' is distinct from '1' or r->>'amount_minor' is distinct from '100'
   or public.artales_confirm_reconciliation_payment(a,c,f,'review-payment-001',pid,100,'EUR') is distinct from r
   or public.artales_confirm_reconciliation_payment(a,c,f,'review-payment-002',pid,100,'EUR')->>'code' is distinct from 'followup_conflict'
   or public.artales_read_wallet_totals(u) is distinct from wallet
   or (select to_jsonb(x) from public.orders x where id=o) is distinct from order_before
   or (select to_jsonb(x) from public.artales_economic_correction_cases x where id=c) is distinct from case_before
   or (select to_jsonb(x) from public.artales_economic_correction_resolutions x where id=original) is distinct from resolution_before
   or (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from public.reader_entitlements x where user_id=u) is distinct from grants_before
   or (select count(*) from public.artales_inbox_messages where user_id=u and delivery_key='care:payment:'||(r->>'followup_id'))<>1
   then raise exception 'Follow-up replay, immutable history or notice failed: %',r; end if;
 s:=public.artales_read_own_reconciliation(u,0)->'offers'->0;
 if s->>'status' is distinct from 'closed' or s->'payment_followup'->>'amount_minor' is distinct from '100'
   or public.artales_read_customer_care(a,t)->>'economic_closed' is distinct from 'true'
   or public.artales_publish_reconciliation_offer(a,c,'review-offer-closed')->>'code' is distinct from 'review_required'
   then raise exception 'Closure projection failed: %',s; end if;
 if not exists(select 1 from artales_economic_private.payment_identity_registry p where p.followup_id=(r->>'followup_id')::uuid
   and p.order_id=o and p.resolution_id is null and p.fingerprint=encode(sha256(convert_to(pid,'UTF8')),'hex')) then raise exception 'Missing identity fence'; end if;
 r:=public.artales_create_manual_qr_order(v,'c2e1b-followup-conflict','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o2:=(r->>'order_id')::uuid;
 if public.artales_fulfill_verified_payment(o2,'manual_qr',pid,500,'EUR',a)->>'code' is distinct from 'payment_identity_conflict' then raise exception 'Follow-up identity reused'; end if;
 raise notice 'PASS: exact partial replacement, consent, shared identity uniqueness, immutable history and wallet, closure and notice';
end;
$$;
reset role;
