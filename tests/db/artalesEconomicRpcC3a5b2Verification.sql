-- Run after C3a.5a fixtures. Only synthetic approvals and payment IDs.
create function public.ci_seller_policy_offer(p_locale text,p_kind text default 'credit_topup')
 returns jsonb language sql immutable as $$
 select jsonb_build_object('kind',p_kind,'package_code',case p_kind when 'credit_topup' then 'credit_5' else 'support_5' end,
   'country','DE','rail','sepa_qr','currency','EUR','amount_cents',500,'base_eur_cents',500,
   'credit_amount',case p_kind when 'credit_topup' then 5 else null end,
   'title',case when p_kind='support' then 'Synthetic support' when p_locale='cs' then 'Zkušební kredity' else 'Synthetic credits' end)
$$;
revoke execute on function public.ci_seller_policy_offer(text,text) from public,anon,authenticated;
grant execute on function public.ci_seller_policy_offer(text,text) to service_role;
do $$
begin
 if has_table_privilege('service_role','artales_legal_private.qr_seller_acceptance_policies','INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.qr_seller_acceptances','UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('anon','artales_legal_private.qr_seller_acceptances','SELECT,INSERT')
   or has_table_privilege('authenticated','artales_legal_private.qr_seller_acceptances','SELECT,INSERT')
   or has_function_privilege('anon','public.artales_read_own_qr_seller_acceptance(uuid,uuid)','execute')
   or has_function_privilege('authenticated','public.artales_read_own_qr_seller_acceptance(uuid,uuid)','execute')
 then raise exception 'Seller acceptance authority leak'; end if;
end $$;
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb; oid uuid;
begin
 r:=public.artales_prepare_qr_contract_review(u,'legal-seller-no-policy','cs',public.ci_seller_policy_offer('cs'));
 if r->>'code' is distinct from 'documents_unavailable' then raise exception 'Missing seller authority not denied: %',r; end if;
 select c.order_id into strict oid from artales_legal_private.qr_confirmations c
 join artales_legal_private.qr_reviews q on q.id=c.review_id where q.request_key='legal-valid-one';
 r:=public.artales_read_own_qr_seller_acceptance(u,oid);
 if r->>'code' is distinct from 'seller_acceptance_unavailable' then raise exception 'Historical seller acceptance fabricated: %',r; end if;
 if exists(select 1 from artales_legal_private.qr_seller_acceptances) then raise exception 'Unexpected acceptance before policy'; end if;
end $$;
reset role;
do $$
declare at_time timestamptz:=clock_timestamp()+interval '2 seconds';
begin
 begin
   insert into artales_legal_private.qr_seller_acceptance_policies(id,merchant_version,terms_revision_id,rights_revision_id,mode,approval_ref,effective_at,cs_statement,en_statement)
   values('ci-seller-wrong','ci-merchant-v2','ci-terms-v1','ci-rights-v2','accept_on_order_submission','CI-synthetic-only',at_time,
     'ARTales přijímá vaši objednávku za potvrzených podmínek.','ARTales accepts your order on the confirmed terms.');
   raise exception 'Expected mismatched policy denial';
 exception when check_violation then
   if sqlerrm<>'Seller policy release scope or time invalid' then raise; end if;
 end;
 begin
   insert into artales_legal_private.qr_seller_acceptance_policies(id,merchant_version,terms_revision_id,rights_revision_id,mode,approval_ref,effective_at,cs_statement,en_statement)
   values('ci-seller-backdated','ci-merchant-v2','ci-terms-v2','ci-rights-v2','accept_on_order_submission','CI-synthetic-only',clock_timestamp()-interval '1 second',
     'ARTales přijímá vaši objednávku za potvrzených podmínek.','ARTales accepts your order on the confirmed terms.');
   raise exception 'Expected backdated policy denial';
 exception when check_violation then
   if sqlerrm<>'Seller policy release scope or time invalid' then raise; end if;
 end;
 insert into artales_legal_private.qr_seller_acceptance_policies(id,merchant_version,terms_revision_id,rights_revision_id,mode,approval_ref,effective_at,cs_statement,en_statement)
 values('ci-seller-policy-v2','ci-merchant-v2','ci-terms-v2','ci-rights-v2','accept_on_order_submission','CI-synthetic-only',at_time,
   'ARTales přijímá vaši objednávku za potvrzených podmínek.','ARTales accepts your order on the confirmed terms.');
end $$;
select pg_sleep(2.1);
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb; k text; q artales_legal_private.qr_reviews%rowtype;
begin
 foreach k in array array['legal-seller-cs','legal-seller-en','legal-seller-rollback'] loop
   r:=public.artales_prepare_qr_contract_review(u,k,case when k='legal-seller-en' then 'en' else 'cs' end,
     public.ci_seller_policy_offer(case when k='legal-seller-en' then 'en' else 'cs' end,case when k='legal-seller-en' then 'support' else 'credit_topup' end));
   if r->>'code' is distinct from 'review_prepared' then raise exception 'Authorized review failed: %',r; end if;
   select * into strict q from artales_legal_private.qr_reviews where request_key=k;
   if q.bundle->'seller_acceptance_policy'->>'id' is distinct from 'ci-seller-policy-v2'
   then raise exception 'Seller policy not bound into review'; end if;
 end loop;
 if exists(select 1 from artales_legal_private.qr_seller_acceptances)
   or exists(select 1 from public.orders where metadata->>'idempotency_key' like 'legal-seller-%')
 then raise exception 'Nonbinding review created seller acceptance or order'; end if;
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-v2';
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'stale_review' then raise exception 'Old prepared review accepted without policy: %',r; end if;
end $$;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';other uuid:='c1000000-0000-4000-8000-000000000003';
 q artales_legal_private.qr_reviews%rowtype; r jsonb; a jsonb; oid uuid; k text;
begin
 foreach k in array array['legal-seller-cs','legal-seller-en'] loop
   select * into strict q from artales_legal_private.qr_reviews where request_key=k;
   r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,false);
   if r->>'code' is distinct from 'invalid_confirmation' then raise exception 'Nonaffirmative seller order accepted'; end if;
   r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
   if r->>'code' is distinct from 'order_confirmed' then raise exception 'Seller order confirmation failed: %',r; end if;
   oid:=(r->>'order_id')::uuid;
   a:=public.artales_read_own_qr_seller_acceptance(u,oid);
   if a->>'code' is distinct from 'seller_acceptance_recorded' or a->>'policy_id' is distinct from 'ci-seller-policy-v2'
     or a->>'locale' is distinct from q.locale
     or a->>'statement_text' is distinct from q.bundle->'seller_acceptance_policy'->>'statement'
     or (a->>'accepted_at')::timestamptz<(r->>'confirmed_at')::timestamptz
     or a->'order_evidence' is distinct from public.artales_read_own_qr_contract_evidence(u,oid)
     or a ?| array['paid_at','delivered_at','contract_concluded_at','supplied_at']
     or public.artales_read_own_qr_seller_acceptance(other,oid)->>'code' is distinct from 'order_not_found'
     or not exists(select 1 from public.orders where id=oid and status='pending_payment' and payment_status='pending' and paid_at is null)
     or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
   then raise exception 'Incorrect seller evidence or premature effect: %',a; end if;
   if public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true) is distinct from r
     or public.artales_read_own_qr_seller_acceptance(u,oid) is distinct from a
   then raise exception 'Replay changed seller acceptance'; end if;
 end loop;
 raise notice 'PASS: paired CS/EN authorized seller event, atomic with order, no payment or communication claim, owner-only replay';
end $$;
reset role;
-- Force acceptance write failure after order/confirmation writes.
create function public.ci_fail_seller_acceptance() returns trigger language plpgsql as $$
begin
 if current_setting('artales.ci.fail_seller_acceptance',true)='yes'
 then raise exception 'CI seller acceptance insert failure' using errcode='23514'; end if;
 return new;
end $$;
create trigger ci_fail_seller_acceptance before insert on artales_legal_private.qr_seller_acceptances
 for each row execute function public.ci_fail_seller_acceptance();
set role service_role;
do $$
declare q artales_legal_private.qr_reviews%rowtype; r jsonb;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-seller-rollback';
 perform set_config('artales.ci.fail_seller_acceptance','yes',true);
 begin
   perform public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
   raise exception 'Expected seller acceptance rollback';
 exception when check_violation then if sqlerrm<>'CI seller acceptance insert failure' then raise; end if; end;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key)
   or exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'=q.request_key)
   or exists(select 1 from artales_legal_private.qr_confirmations where review_id=q.id)
 then raise exception 'Seller acceptance failure left partial order'; end if;
 perform set_config('artales.ci.fail_seller_acceptance','no',true);
 r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'Seller acceptance retry failed: %',r; end if;
end $$;
reset role;
drop trigger ci_fail_seller_acceptance on artales_legal_private.qr_seller_acceptances;
drop function public.ci_fail_seller_acceptance();
-- Verify old reviewed pending order without acceptance cannot acquire a
-- verified fulfillment; the prior synthetic paid historical order remains.
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';admin uuid:='c1000000-0000-4000-8000-000000000001';
 q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype;
 r jsonb; a jsonb; marker jsonb;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-english';
 select * into strict c from artales_legal_private.qr_confirmations where review_id=q.id;
 begin
   perform public.artales_fulfill_verified_payment(c.order_id,'manual_qr','ci-no-seller-payment',500,'EUR',admin);
   raise exception 'Expected seller acceptance fulfillment fence';
 exception when check_violation then if sqlerrm<>'Reviewed QR payment requires seller acceptance' then raise; end if; end;
 if exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=c.order_id::text)
 or not exists(select 1 from public.orders where id=c.order_id and status='pending_payment' and paid_at is null)
 then raise exception 'Denied seller acceptance left payment effect'; end if;
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-seller-cs';
 select * into strict c from artales_legal_private.qr_confirmations where review_id=q.id;
 a:=public.artales_read_own_qr_seller_acceptance(u,c.order_id);
 r:=public.artales_fulfill_verified_payment(c.order_id,'manual_qr','ci-with-seller-payment',500,'EUR',admin);
 if r->>'code' is distinct from 'fulfilled' then raise exception 'Accepted order fulfillment failed: %',r; end if;
 select metadata->'economic_payment_v1' into strict marker from public.orders where id=c.order_id;
 if marker->>'amount_minor' is distinct from '500' or marker->>'currency' is distinct from 'EUR'
   or marker->>'verification_method' is distinct from 'admin_attestation'
   or marker->'received_at' is distinct from 'null'::jsonb
   or public.artales_read_own_qr_seller_acceptance(u,c.order_id) is distinct from a
 then raise exception 'Payment provenance or seller event changed: %',marker; end if;
 raise notice 'PASS: acceptance fence, rollback, actual verified payment remains separate and received_at unknown';
end $$;
reset role;
do $$
begin
 begin
   update artales_legal_private.qr_seller_acceptances set statement_text='changed';
   raise exception 'Expected seller acceptance immutability';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
 begin
   update artales_legal_private.qr_seller_acceptance_policies set approval_ref='changed';
   raise exception 'Expected seller policy immutability';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
end $$;
drop function public.ci_seller_policy_offer(text,text);
