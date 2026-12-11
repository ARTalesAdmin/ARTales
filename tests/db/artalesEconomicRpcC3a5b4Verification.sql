-- C3a.5b.4.1 verification; existing C3 fixtures have old events already.
set timezone='UTC';
do $$
begin
 if exists(select 1 from artales_legal_private.qr_communication_queue)
 or has_table_privilege('anon','artales_legal_private.qr_communication_queue','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('authenticated','artales_legal_private.qr_communication_queue','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('service_role','artales_legal_private.qr_communication_queue','INSERT,UPDATE,DELETE,TRUNCATE')
 or not has_table_privilege('service_role','artales_legal_private.qr_communication_queue','SELECT')
 or has_function_privilege('anon','artales_legal_private.enqueue_qr_communication()','execute')
 or has_function_privilege('authenticated','artales_legal_private.enqueue_qr_communication()','execute')
 or has_function_privilege('service_role','artales_legal_private.enqueue_qr_communication()','execute')
 then raise exception 'Queue authority or historical backfill mismatch'; end if;
end $$;
-- Separate transaction: prepare is not a binding order or communication.
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb; l text; offer jsonb;
begin
 foreach l in array array['cs','en'] loop
   offer:=jsonb_build_object('kind',case l when 'cs' then 'credit_topup' else 'support' end,
     'package_code',case l when 'cs' then 'credit_5' else 'support_5' end,
     'country','DE','rail','sepa_qr','currency','EUR','amount_cents',500,'base_eur_cents',500,
     'credit_amount',case when l='cs' then 5 else null end,
     'title',case l when 'cs' then 'Zkušební kredity' else 'Synthetic support' end);
   r:=public.artales_prepare_qr_contract_review(u,'legal-comm-'||l,l,offer);
   if r->>'code' is distinct from 'review_prepared' then raise exception 'Communication fixture review failed: %',r; end if;
 end loop;
 if exists(select 1 from artales_legal_private.qr_communication_queue) then
   raise exception 'Unconfirmed review queued communication'; end if;
end $$;
reset role;

-- Simulate queue failure after acceptance/payment source insert.
create function public.ci_fail_qr_communication() returns trigger language plpgsql as $$
begin
 if current_setting('artales.ci.fail_communication',true)='yes'
 then raise exception 'CI communication queue insert failure' using errcode='23514'; end if;
 return new;
end $$;
create trigger ci_fail_qr_communication before insert on artales_legal_private.qr_communication_queue
 for each row execute function public.ci_fail_qr_communication();

set role service_role;
do $$
declare q artales_legal_private.qr_reviews%rowtype; r jsonb; evt artales_legal_private.qr_communication_queue%rowtype;
 k text; oid uuid; expected jsonb; snapshot bytea;
begin
 foreach k in array array['legal-comm-cs','legal-comm-en'] loop
   select * into strict q from artales_legal_private.qr_reviews where request_key=k;
   if k='legal-comm-cs' then
     perform set_config('artales.ci.fail_communication','yes',true);
     begin
       perform public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
       raise exception 'Expected communication queue rollback';
     exception when check_violation then
       if sqlerrm<>'CI communication queue insert failure' then raise; end if;
     end;
     if exists(select 1 from public.orders where metadata->>'idempotency_key'=k)
       or exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'=k)
       or exists(select 1 from artales_legal_private.qr_confirmations where review_id=q.id)
       or exists(select 1 from artales_legal_private.qr_communication_queue)
     then raise exception 'Queue failure left partial order or event'; end if;
     perform set_config('artales.ci.fail_communication','no',true);
   end if;
   r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
   if r->>'code' is distinct from 'order_confirmed' then raise exception 'Communication order failed: %',r; end if;
   oid:=(r->>'order_id')::uuid;
   select * into strict evt from artales_legal_private.qr_communication_queue where order_id=oid and kind='seller_acceptance';
   expected:=public.artales_read_own_qr_seller_acceptance(q.user_id,oid);
   snapshot:=evt.source_utf8;
   if evt.recipient_user_id is distinct from q.user_id or evt.locale is distinct from q.locale
     or evt.acceptance_id::text is distinct from expected->>'acceptance_id' or evt.receipt_id is not null
     or evt.document_format is distinct from 'artales-qr-seller-acceptance-v1'
     or convert_from(snapshot,'UTF8')::jsonb is distinct from expected
     or evt.source_sha256 is distinct from encode(sha256(snapshot),'hex')
     or evt.queued_at<(expected->>'accepted_at')::timestamptz
     or exists(select 1 from artales_legal_private.qr_communication_queue where order_id=oid and kind='verified_payment')
     or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
   then raise exception 'Incorrect queued seller source'; end if;
   if public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true) is distinct from r
     or (select count(*) from artales_legal_private.qr_communication_queue where order_id=oid)<>1
     or (select source_utf8 from artales_legal_private.qr_communication_queue where id=evt.id) is distinct from snapshot
   then raise exception 'Order replay duplicated or changed queue'; end if;
 end loop;
 raise notice 'PASS: paired seller queue, exact source bytes, recipient, atomic rollback and replay';
end $$;
reset role;

set role service_role;
do $$
declare q artales_legal_private.qr_reviews%rowtype; oid uuid; r jsonb; evt artales_legal_private.qr_communication_queue%rowtype;
 k text; expected jsonb; snapshot bytea; admin uuid:='c1000000-0000-4000-8000-000000000001';
begin
 foreach k in array array['legal-comm-cs','legal-comm-en'] loop
   select * into strict q from artales_legal_private.qr_reviews where request_key=k;
   select order_id into strict oid from artales_legal_private.qr_confirmations where review_id=q.id;
   if k='legal-comm-cs' then
     perform set_config('artales.ci.fail_communication','yes',true);
     begin
       perform public.artales_fulfill_verified_payment(oid,'manual_qr','ci-comm-'||k,500,'EUR',admin);
       raise exception 'Expected payment communication queue rollback';
     exception when check_violation then
       if sqlerrm<>'CI communication queue insert failure' then raise; end if;
     end;
     if exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
       or exists(select 1 from artales_legal_private.qr_payment_receipts where order_id=oid)
       or exists(select 1 from artales_legal_private.qr_communication_queue where order_id=oid and kind='verified_payment')
       or not exists(select 1 from public.orders where id=oid and status='pending_payment' and paid_at is null
         and provider_payment_id is null and not (metadata ? 'economic_payment_v1'))
       or exists(select 1 from public.order_items where order_id=oid and fulfillment_status='fulfilled')
     then raise exception 'Queue failure left partial payment or fulfillment'; end if;
     perform set_config('artales.ci.fail_communication','no',true);
   end if;
   r:=public.artales_fulfill_verified_payment(oid,'manual_qr','ci-comm-'||k,500,'EUR',admin);
   if r->>'code' is distinct from 'fulfilled' then raise exception 'Queued payment failed: %',r; end if;
   select * into strict evt from artales_legal_private.qr_communication_queue where order_id=oid and kind='verified_payment';
   snapshot:=evt.source_utf8;
   expected:=public.artales_read_own_qr_payment_receipt(q.user_id,oid);
   if evt.recipient_user_id is distinct from q.user_id or evt.locale is distinct from q.locale
     or evt.receipt_id::text is distinct from expected->>'receipt_id'
     or evt.acceptance_id::text is distinct from expected->'seller_acceptance'->>'acceptance_id'
     or evt.document_format is distinct from 'artales-qr-payment-receipt-v1'
     or convert_from(snapshot,'UTF8')::jsonb is distinct from expected
     or evt.source_sha256 is distinct from encode(sha256(snapshot),'hex')
     or evt.queued_at<(expected->>'issued_at')::timestamptz
     or expected->'received_at' is distinct from 'null'::jsonb
     or expected ?| array['provider_payment_id','emission_id','delivered_at','dispatched_at','refunded_at']
     or expected->>'issued_at_credit' is distinct from (case k when 'legal-comm-cs' then '5' else '0' end)
   then raise exception 'Incorrect queued payment source'; end if;
   if public.artales_fulfill_verified_payment(oid,'manual_qr','ci-comm-'||k,500,'EUR',admin) is distinct from r
     or (select count(*) from artales_legal_private.qr_communication_queue where order_id=oid)<>2
     or (select source_utf8 from artales_legal_private.qr_communication_queue where id=evt.id) is distinct from snapshot
   then raise exception 'Payment replay duplicated or changed queue'; end if;
   if k='legal-comm-cs' then
     r:=public.artales_open_economic_correction(oid,admin,'payment_failure');
     if r->>'ok' is distinct from 'true'
       or (select source_utf8 from artales_legal_private.qr_communication_queue where id=evt.id) is distinct from snapshot
       or (select count(*) from artales_legal_private.qr_communication_queue where order_id=oid)<>2
     then raise exception 'Correction altered original communication source'; end if;
   end if;
 end loop;
 raise notice 'PASS: payment queue rollback/retry, source proof, no extra economic event, correction separation';
end $$;
reset role;
drop trigger ci_fail_qr_communication on artales_legal_private.qr_communication_queue;
drop function public.ci_fail_qr_communication();
do $$
begin
 if (select count(*) from artales_legal_private.qr_communication_queue)<>4
 then raise exception 'Unexpected communication queue cardinality'; end if;
 begin
   update artales_legal_private.qr_communication_queue set queued_at=clock_timestamp();
   raise exception 'Expected immutable queue';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
 raise notice 'PASS: queue is append-only, no historic communications created';
end $$;
