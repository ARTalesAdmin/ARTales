-- Prior synthetic fixtures: legal-seller-cs already fulfilled; en support
-- and rollback top-up pending. No production data.
do $$
begin
 if has_schema_privilege('anon','artales_legal_private','usage')
 or has_schema_privilege('authenticated','artales_legal_private','usage')
 or has_table_privilege('anon','artales_legal_private.qr_payment_receipts','SELECT,INSERT')
 or has_table_privilege('authenticated','artales_legal_private.qr_payment_receipts','SELECT,INSERT')
 or has_table_privilege('service_role','artales_legal_private.qr_payment_receipts','UPDATE,DELETE,TRUNCATE')
 or has_function_privilege('anon','public.artales_read_own_qr_payment_receipt(uuid,uuid)','execute')
 or has_function_privilege('authenticated','public.artales_read_own_qr_payment_receipt(uuid,uuid)','execute')
 or not has_function_privilege('service_role','public.artales_read_own_qr_payment_receipt(uuid,uuid)','execute')
 then raise exception 'Receipt authority mismatch'; end if;
end $$;
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';other uuid:='c1000000-0000-4000-8000-000000000003';
 oid uuid; old_order uuid;
begin
 select c.order_id into strict old_order from artales_legal_private.qr_confirmations c
 join artales_legal_private.qr_reviews q on q.id=c.review_id where q.request_key='legal-seller-cs';
 select c.order_id into strict oid from artales_legal_private.qr_confirmations c
 join artales_legal_private.qr_reviews q on q.id=c.review_id where q.request_key='legal-seller-en';
 if public.artales_read_own_qr_payment_receipt(u,old_order)->>'code' is distinct from 'payment_receipt_unavailable'
 or public.artales_read_own_qr_payment_receipt(u,oid)->>'code' is distinct from 'payment_receipt_unavailable'
 or public.artales_read_own_qr_payment_receipt(other,oid)->>'code' is distinct from 'order_not_found'
 then raise exception 'Unverified, old or cross-account receipt fabricated'; end if;
 begin
   insert into artales_legal_private.qr_payment_receipts(order_id) values(old_order);
   raise exception 'Expected historical receipt denial';
 exception when check_violation then
   if sqlerrm<>'Receipt requires new verified fulfillment and matching original evidence' then raise; end if;
 end;
 begin
   update public.orders set status='fulfilled',payment_status='paid' where id=oid;
   raise exception 'Expected fake fulfillment receipt denial';
 exception when check_violation then
   if sqlerrm<>'Receipt requires new verified fulfillment and matching original evidence' then raise; end if;
 end;
 if exists(select 1 from artales_legal_private.qr_payment_receipts) then raise exception 'Premature receipt exists'; end if;
 raise notice 'PASS: no retroactive or unproven receipt, cross-account denied';
end $$;
reset role;

create function public.ci_fail_qr_payment_receipt() returns trigger language plpgsql as $$
begin
 if current_setting('artales.ci.fail_receipt',true)='yes'
 then raise exception 'CI payment receipt insert failure' using errcode='23514'; end if;
 return new;
end $$;
create trigger ci_fail_qr_payment_receipt before insert on artales_legal_private.qr_payment_receipts
 for each row execute function public.ci_fail_qr_payment_receipt();
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; admin uuid:='c1000000-0000-4000-8000-000000000001';
 oid uuid; r jsonb; replay jsonb; receipt jsonb; acceptance jsonb;
begin
 select c.order_id into strict oid from artales_legal_private.qr_confirmations c
 join artales_legal_private.qr_reviews q on q.id=c.review_id where q.request_key='legal-seller-rollback';
 acceptance:=public.artales_read_own_qr_seller_acceptance(u,oid);
 perform set_config('artales.ci.fail_receipt','yes',true);
 begin
   perform public.artales_fulfill_verified_payment(oid,'manual_qr','ci-receipt-topup',500,'EUR',admin);
   raise exception 'Expected receipt atomic rollback';
 exception when check_violation then if sqlerrm<>'CI payment receipt insert failure' then raise; end if; end;
 if exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
 or exists(select 1 from artales_legal_private.qr_payment_receipts where order_id=oid)
 or not exists(select 1 from public.orders where id=oid and status='pending_payment' and paid_at is null
   and provider_payment_id is null and not (metadata ? 'economic_payment_v1'))
 or exists(select 1 from public.order_items where order_id=oid and fulfillment_status='fulfilled')
 then raise exception 'Failed receipt left partial payment or fulfillment'; end if;
 perform set_config('artales.ci.fail_receipt','no',true);
 r:=public.artales_fulfill_verified_payment(oid,'manual_qr','ci-receipt-topup',500,'EUR',admin);
 if r->>'code' is distinct from 'fulfilled' or r->>'issued_at_credit' is distinct from '5'
 then raise exception 'Receipt top-up retry failed: %',r; end if;
 receipt:=public.artales_read_own_qr_payment_receipt(u,oid);
 if receipt->>'code' is distinct from 'payment_receipt_recorded'
 or receipt->>'amount_minor' is distinct from '500' or receipt->>'currency' is distinct from 'EUR'
 or receipt->>'issued_at_credit' is distinct from '5' or receipt->'received_at' is distinct from 'null'::jsonb
 or receipt->>'verification_method' is distinct from 'admin_attestation'
 or receipt->'seller_acceptance' is distinct from acceptance
 or receipt ?| array['provider_payment_id','emission_id','verified_by_user_id','refunded_at','delivered_at']
 or (receipt->>'issued_at')::timestamptz<(receipt->>'verified_at')::timestamptz
 or (receipt->>'verified_at')::timestamptz<>(receipt->>'fulfilled_at')::timestamptz
 then raise exception 'Incorrect receipt proof: %',receipt; end if;
 replay:=public.artales_fulfill_verified_payment(oid,'manual_qr','ci-receipt-topup',500,'EUR',admin);
 if replay is distinct from r or public.artales_read_own_qr_payment_receipt(u,oid) is distinct from receipt
 or (select count(*) from artales_legal_private.qr_payment_receipts where order_id=oid)<>1
 or (select count(*) from public.reader_credit_ledger where metadata->>'order_id'=oid::text and source='purchase')<>1
 then raise exception 'Fulfillment replay duplicated receipt or emission'; end if;
 begin
   update public.orders set metadata=metadata||jsonb_build_object('payment_verified_at',clock_timestamp()) where id=oid;
   raise exception 'Expected payment provenance immutability';
 exception when check_violation then
   if sqlerrm<>'Original verified payment evidence is immutable' then raise; end if;
 end;
 r:=public.artales_open_economic_correction(oid,admin,'payment_failure');
 if r->>'ok' is distinct from 'true' then raise exception 'Correction after receipt failed: %',r; end if;
 if public.artales_read_own_qr_payment_receipt(u,oid) is distinct from receipt then
   raise exception 'Correction rewrote original payment receipt'; end if;
 raise notice 'PASS: atomic receipt rollback, exactly one issuance and receipt, immutable source and correction separation';
end $$;
reset role;
drop trigger ci_fail_qr_payment_receipt on artales_legal_private.qr_payment_receipts;
drop function public.ci_fail_qr_payment_receipt();
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';other uuid:='c1000000-0000-4000-8000-000000000003';
 admin uuid:='c1000000-0000-4000-8000-000000000001'; oid uuid;r jsonb;receipt jsonb;
begin
 select c.order_id into strict oid from artales_legal_private.qr_confirmations c
 join artales_legal_private.qr_reviews q on q.id=c.review_id where q.request_key='legal-seller-en';
 r:=public.artales_fulfill_verified_payment(oid,'manual_qr','ci-receipt-support',500,'EUR',admin);
 if r->>'code' is distinct from 'fulfilled' then raise exception 'Support receipt payment failed: %',r; end if;
 receipt:=public.artales_read_own_qr_payment_receipt(u,oid);
 if receipt->>'code' is distinct from 'payment_receipt_recorded'
 or receipt->>'issued_at_credit' is distinct from '0' or receipt->'received_at' is distinct from 'null'::jsonb
 or receipt->'seller_acceptance'->>'locale' is distinct from 'en'
 or public.artales_read_own_qr_payment_receipt(other,oid)->>'code' is distinct from 'order_not_found'
 or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
 then raise exception 'Support receipt incorrect: %',receipt; end if;
end $$;
reset role;
do $$
begin
 if (select count(*) from artales_legal_private.qr_payment_receipts)<>2 then raise exception 'Unexpected receipt cardinality'; end if;
 begin
   update artales_legal_private.qr_payment_receipts set amount_minor=amount_minor+1;
   raise exception 'Expected receipt immutability';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
 raise notice 'PASS: support has no AT, two original receipts, immutable receipt snapshot';
end $$;
