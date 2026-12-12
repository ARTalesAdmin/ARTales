-- Run after the isolated C2 suites; never on production.
-- No release, no checkout; browser roles cannot call or inspect evidence.
do $$
declare f regprocedure; role_name text; t text;
begin
 foreach role_name in array array['anon','authenticated'] loop
   foreach f in array array[
    'public.artales_prepare_qr_contract_review(uuid,text,text,jsonb)'::regprocedure,
    'public.artales_confirm_qr_contract_review(uuid,uuid,text,jsonb,boolean,boolean)'::regprocedure,
    'public.artales_read_own_qr_contract_evidence(uuid,uuid)'::regprocedure] loop
     if has_function_privilege(role_name,f,'execute') then raise exception 'Browser can call legal RPC'; end if;
   end loop;
   if has_schema_privilege(role_name,'artales_legal_private','usage') then raise exception 'Browser can access legal schema'; end if;
   foreach t in array array['merchant_versions','document_releases','qr_reviews','qr_confirmations'] loop
     if has_table_privilege(role_name,'artales_legal_private.'||t,'SELECT,INSERT,UPDATE,DELETE') then raise exception 'Browser can access legal table'; end if;
   end loop;
 end loop;
 if has_table_privilege('service_role','artales_legal_private.document_releases','INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.merchant_versions','INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.qr_confirmations','UPDATE,DELETE,TRUNCATE')
   then raise exception 'Application can rewrite/promote legal evidence'; end if;
end $$;
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb;
begin
 r:=public.artales_prepare_qr_contract_review(u,'legal-before-release','cs',
 '{"kind":"credit_topup","package_code":"credit_5","country":"DE","rail":"sepa_qr","currency":"EUR","amount_cents":500,"base_eur_cents":500,"credit_amount":5,"title":"Synthetic credit pack"}');
 if r->>'code' is distinct from 'documents_unavailable' then raise exception 'Unreleased documents accepted: %',r; end if;
 if exists(select 1 from artales_legal_private.qr_reviews) then raise exception 'Unexpected review'; end if;
 -- The read-only application role holds a shared release fence without any
 -- INSERT/UPDATE/DELETE/TRUNCATE grant on the document catalog.
 if not exists(select 1 from pg_locks where locktype='advisory' and pid=pg_backend_pid()
   and classid=0 and objid=647128031 and objsubid=1 and mode='ShareLock' and granted)
   then raise exception 'Checkout release read fence missing'; end if;
end $$;
reset role;
\ir artalesEconomicRpcC3a4c1Fixture.sql

set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb; again jsonb;
 k text;
begin
 foreach k in array array['legal-valid-one','legal-stale-doc','legal-rollback','legal-concurrent','legal-english'] loop
   r:=public.artales_prepare_qr_contract_review(u,k,case when k='legal-english' then 'en' else 'cs' end,public.ci_qr_review_offer());
   if r->>'code' is distinct from 'review_prepared' or r->'review'->'merchant'->>'id' is distinct from 'ci-merchant-v1'
      or r->'review'->>'early_supply' is distinct from 'not_requested' then raise exception 'Review failed: %',r; end if;
   if k='legal-english' then
     if r->'review'->'terms'->>'content' is distinct from 'Synthetic terms V1'
       or r->'review'->'terms'->>'id' is distinct from 'ci-terms-v1:en'
       or r->'review'->>'binding_action_text' is distinct from 'Order with obligation to pay' then raise exception 'English review: %',r; end if;
   else
     if r->'review'->'terms'->>'content' is distinct from 'Zkušební podmínky V1'
       or r->'review'->'terms'->>'id' is distinct from 'ci-terms-v1:cs'
       or r->'review'->>'binding_action_text' is distinct from 'Objednávka zavazující k platbě' then raise exception 'CS review: %',r; end if;
   end if;
   again:=public.artales_prepare_qr_contract_review(u,k,case when k='legal-english' then 'en' else 'cs' end,public.ci_qr_review_offer());
   if again is distinct from r then raise exception 'Review replay changed: %',again; end if;
 end loop;
 if public.artales_prepare_qr_contract_review(u,'legal-valid-one','en',public.ci_qr_review_offer())->>'code' is distinct from 'request_conflict'
   or public.artales_prepare_qr_contract_review(u,'legal-invalid','cs',public.ci_qr_review_offer()||'{"credit_amount":null}') ->>'code' is distinct from 'invalid_review'
   then raise exception 'Review locale/offer conflict accepted'; end if;
 if exists(select 1 from public.orders where metadata->>'idempotency_key' like 'legal-%') then raise exception 'Review created a payable order'; end if;
 -- Historical own order remains explicitly unknown; not synthesized.
 if public.artales_read_own_qr_contract_evidence(u,'c2000000-0000-4000-8000-000000000009')->>'code' is distinct from 'historical_evidence_unavailable'
   or public.artales_read_own_qr_contract_evidence('c1000000-0000-4000-8000-000000000003','c2000000-0000-4000-8000-000000000009')->>'code' is distinct from 'order_not_found'
   then raise exception 'Historical or cross-account evidence incorrect'; end if;
 raise notice 'PASS: release-only exact paired review, language, no order, historical unknown and own access';
end $$;
-- Confirm in a later transaction, as in a real two-step checkout.
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; other uuid:='c1000000-0000-4000-8000-000000000003';
 q artales_legal_private.qr_reviews%rowtype; r jsonb; c jsonb; oid uuid;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-valid-one';
 if public.artales_confirm_qr_contract_review(other,q.id,q.review_digest,q.offer,true,true)->>'code' is distinct from 'review_unavailable'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,false,true)->>'code' is distinct from 'invalid_confirmation'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,false)->>'code' is distinct from 'invalid_confirmation'
   or public.artales_confirm_qr_contract_review(u,q.id,repeat('0',64),q.offer,true,true)->>'code' is distinct from 'stale_review'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer||'{"amount_cents":600,"base_eur_cents":600}',true,true)->>'code' is distinct from 'stale_review'
   then raise exception 'Invalid affirmative action, quote digest, owner or price accepted'; end if;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key) then raise exception 'Denial created order'; end if;
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'Confirm failed: %',r; end if;
 oid:=(r->>'order_id')::uuid;
 c:=public.artales_read_own_qr_contract_evidence(u,oid);
 if c->>'code' is distinct from 'order_confirmation_recorded' or c->'review'->>'review_digest' is distinct from q.review_digest
   or c->>'evidence_id' is distinct from r->>'evidence_id' or c->>'terms_accepted' is distinct from 'true'
   or c->>'binding_action_confirmed' is distinct from 'true' or c->'review'->'terms'->>'content' is distinct from 'Zkušební podmínky V1'
   or c ? 'paid_at' or c ? 'seller_accepted_at' or c ? 'supplied_at' or c ? 'delivered_at'
   or public.artales_read_own_qr_contract_evidence(other,oid)->>'code' is distinct from 'order_not_found'
   or not exists(select 1 from public.orders where id=oid and status='pending_payment' and payment_status='pending')
   or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
   then raise exception 'Evidence or premature supply: %',c; end if;
 if public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true) is distinct from r then raise exception 'Confirmation replay changed'; end if;
end $$;
-- Direct legacy RPC cannot create a new order without evidence. Failure at
-- commit/constraint boundary rolls back all three old economic records.
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb;
begin
 begin
   r:=public.artales_create_manual_qr_order(u,'legal-bypass','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic credit pack');
   if r->>'code' is distinct from 'order_created' then raise exception 'Unexpected legacy RPC: %',r; end if;
   set constraints all immediate;
   raise exception 'Expected legal evidence fence';
 exception when check_violation then
   if sqlerrm<>'New QR order requires atomic legal evidence' then raise; end if;
 end;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'='legal-bypass')
   or exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'='legal-bypass')
   then raise exception 'Bypass left partial records'; end if;
 raise notice 'PASS: customer confirmation and legacy writer fence';
end $$;
reset role;

-- Owner cannot silently edit immutable history; invalid hash and backdating fail.
do $$
begin
 begin
   update artales_legal_private.document_releases set cs_content='changed' where revision_id='ci-terms-v1';
   raise exception 'Expected immutable legal document';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
 begin
   insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,previous_revision_id,effective_at,cs_content,en_content,cs_sha256,en_sha256)
    values('ci-terms-bad-hash','terms','ci-merchant-v1','ci-terms-v1',clock_timestamp()+interval '1 day','x','y',repeat('0',64),repeat('0',64));
   raise exception 'Expected digest denial';
 exception when check_violation then null; end;
 begin
   insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,previous_revision_id,effective_at,cs_content,en_content,cs_sha256,en_sha256)
    values('ci-terms-backdated','terms','ci-merchant-v1','ci-terms-v1',clock_timestamp()-interval '1 day','x','y',
      encode(sha256(convert_to('x','UTF8')),'hex'),encode(sha256(convert_to('y','UTF8')),'hex'));
   raise exception 'Expected backdate denial';
 exception when check_violation then if sqlerrm<>'Legal document release cannot be backdated' then raise; end if; end;
end $$;
-- Inject failure at the final evidence insert (order/intent/item must roll back).
create function public.ci_fail_qr_legal_confirmation() returns trigger language plpgsql as $$
begin
 if current_setting('artales.ci.fail_legal',true)='yes' then raise exception 'CI legal evidence insert failure' using errcode='23514'; end if;
 return new;
end $$;
create trigger ci_fail_qr_legal_confirmation before insert on artales_legal_private.qr_confirmations
 for each row execute function public.ci_fail_qr_legal_confirmation();
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; q artales_legal_private.qr_reviews%rowtype;r jsonb; oid uuid;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-rollback';
 perform set_config('artales.ci.fail_legal','yes',true);
 begin
   perform public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
   raise exception 'Expected atomic rollback';
 exception when check_violation then if sqlerrm<>'CI legal evidence insert failure' then raise; end if; end;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key)
   or exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'=q.request_key)
   or exists(select 1 from artales_legal_private.qr_confirmations where review_id=q.id)
   then raise exception 'Legal rollback left partial effects'; end if;
 perform set_config('artales.ci.fail_legal','no',true);
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'Retry failed: %',r; end if;
end $$;
reset role;
drop trigger ci_fail_qr_legal_confirmation on artales_legal_private.qr_confirmations;
drop function public.ci_fail_qr_legal_confirmation();
-- Confirm one more review with EN before publishing the next seller version.
set role service_role;
do $$
declare q artales_legal_private.qr_reviews%rowtype;r jsonb;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-english';
 r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'English confirmation failed'; end if;
end $$;
reset role;
