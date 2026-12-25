-- Disposable PostgreSQL/Supabase only. All identities, releases and payments are synthetic.
-- C3 must start empty: no old order or policy is retroactively confirmed.
do $$
declare t text; f regprocedure; role_name text;
begin
  foreach t in array array['merchant_versions','document_releases','qr_reviews','qr_confirmations'] loop
    if not coalesce((select relrowsecurity from pg_class where oid=('artales_legal_private.'||t)::regclass),false)
      then raise exception 'Missing legal RLS: %',t; end if;
    if exists(select 1 from pg_roles where rolname in ('anon','authenticated')
      and has_table_privilege(rolname,'artales_legal_private.'||t,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE'))
      then raise exception 'Browser can access legal table %',t; end if;
    execute format('select count(*) from artales_legal_private.%I',t) into strict role_name;
    if role_name<>'0' then raise exception 'Migration populated legal evidence: %',t; end if;
  end loop;
  foreach role_name in array array['anon','authenticated'] loop
    if has_schema_privilege(role_name,'artales_legal_private','USAGE') then raise exception 'Browser can access legal schema'; end if;
    foreach f in array array[
      'public.artales_prepare_qr_contract_review(uuid,text,text,jsonb)'::regprocedure,
      'public.artales_read_own_qr_contract_review(uuid,uuid)'::regprocedure,
      'public.artales_confirm_qr_contract_review(uuid,uuid,text,jsonb,boolean,boolean)'::regprocedure,
      'public.artales_read_own_qr_contract_evidence(uuid,uuid)'::regprocedure] loop
      if has_function_privilege(role_name,f,'EXECUTE') or not has_function_privilege('service_role',f,'EXECUTE')
        or (select prosecdef from pg_proc where oid=f) then raise exception 'Bad legal RPC authority %',f; end if;
    end loop;
  end loop;
  if has_table_privilege('service_role','artales_legal_private.document_releases','INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.merchant_versions','INSERT,UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.qr_confirmations','UPDATE,DELETE,TRUNCATE')
   or has_table_privilege('service_role','artales_legal_private.qr_reviews','UPDATE,DELETE,TRUNCATE')
    then raise exception 'Application can publish or rewrite legal evidence'; end if;
end $$;
insert into public.profiles(id,role,is_active,profile_completed_at) values
 ('c3100000-0000-4000-8000-000000000001','reader',true,now()),
 ('c3100000-0000-4000-8000-000000000002','reader',true,now()),
 ('c3100000-0000-4000-8000-000000000003','reader',true,null),
 ('c3100000-0000-4000-8000-000000000004','reader',false,now()),
 ('c3100000-0000-4000-8000-000000000005','reader',true,now());
update public.profiles set profile_completed_at=now() where id in ('c1000000-0000-4000-8000-000000000002','c2400000-0000-4000-8000-000000000005');
create function public.ci_qr_contract_offer(p_support boolean default false) returns jsonb language sql immutable set search_path=pg_catalog as $$
 select case when p_support then '{"kind":"support","package_code":"support_5","country":"CZ","rail":"cz_domestic_qr","currency":"CZK","amount_cents":12500,"base_eur_cents":500,"credit_amount":null,"title":"Synthetic support"}'::jsonb
 else '{"kind":"credit_topup","package_code":"credit_5","country":"DE","rail":"sepa_qr","currency":"EUR","amount_cents":500,"base_eur_cents":500,"credit_amount":5,"title":"Synthetic credit pack"}'::jsonb end
$$;
revoke execute on function public.ci_qr_contract_offer(boolean) from public,anon,authenticated;
grant execute on function public.ci_qr_contract_offer(boolean) to service_role;
set role service_role;
do $$
declare u uuid:='c3100000-0000-4000-8000-000000000001';
begin
 if public.artales_prepare_qr_contract_review(u,'c3-no-release','cs',public.ci_qr_contract_offer())->>'code' is distinct from 'documents_unavailable'
   or exists(select 1 from artales_legal_private.qr_reviews) then raise exception 'Unreleased checkout accepted'; end if;
 if public.artales_read_own_qr_contract_evidence('c1000000-0000-4000-8000-000000000002','c1400000-0000-4000-8000-000000000002')->>'code' is distinct from 'historical_evidence_unavailable'
   or public.artales_read_own_qr_contract_evidence(u,'c1400000-0000-4000-8000-000000000002')->>'code' is distinct from 'order_not_found' then raise exception 'Historical order evidence invented or disclosed'; end if;
end $$;
reset role;

-- Invalid merchant shape, bad hashes, draft IDs and backdating are denied.
do $$
declare m jsonb:='{"id":"ci-merchant-v1","brand":"Synthetic","legalName":"CI seller one","legalForm":"sole-trader","registrationNumber":"00000000","street":"Synthetic 1","postalCode":"000 00","city":"Test","countryCode":"CZ","email":"ci@example.invalid","phone":"+420 000 000 000"}';
begin
 begin insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-v1',m||'{"legalForm":null}');
  raise exception 'Null legal form accepted'; exception when check_violation then null; end;
 begin insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-v1',m||'{"extra":true}');
  raise exception 'Extra snapshot field accepted'; exception when check_violation then null; end;
 insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-v1',m);
 begin insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 values('ci-terms-draft','terms','ci-merchant-v1',clock_timestamp()+interval '1 day','x','y',encode(sha256(convert_to('x','UTF8')),'hex'),encode(sha256(convert_to('y','UTF8')),'hex'));
  raise exception 'Draft accepted'; exception when check_violation then null; end;
 begin insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 values('ci-bad-hash','terms','ci-merchant-v1',clock_timestamp()+interval '1 day','x','y',repeat('0',64),repeat('0',64));
  raise exception 'Bad hash accepted'; exception when check_violation then null; end;
 begin insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 values('ci-backdated','terms','ci-merchant-v1',clock_timestamp()-interval '1 day','x','y',encode(sha256(convert_to('x','UTF8')),'hex'),encode(sha256(convert_to('y','UTF8')),'hex'));
  raise exception 'Backdating accepted'; exception when check_violation then null; end;
end $$;
-- Terms and rights at different effective times cannot form a released pair.
begin;
do $$ declare at_time timestamptz:=clock_timestamp()+interval '1 second'; begin
 insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 select rev,kind,'ci-merchant-v1',eff,cs,en,encode(sha256(convert_to(cs,'UTF8')),'hex'),encode(sha256(convert_to(en,'UTF8')),'hex')
 from (values('ci-unpaired-terms','terms',at_time,'A','B'),('ci-unpaired-rights','consumer_rights',at_time+interval '1 millisecond','C','D')) d(rev,kind,eff,cs,en);
end $$;
select pg_sleep(1.1);
set local role service_role;
do $$ begin
 if public.artales_prepare_qr_contract_review('c3100000-0000-4000-8000-000000000001','c3-unpaired','cs',public.ci_qr_contract_offer())->>'code' is distinct from 'documents_unavailable' then raise exception 'Unpaired release accepted'; end if;
end $$;
rollback;
-- Admit only synthetic paired terms/rights and both exact languages.
do $$ declare at_time timestamptz:=clock_timestamp()+interval '1 second'; begin
 insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 select rev,kind,'ci-merchant-v1',at_time,cs,en,encode(sha256(convert_to(cs,'UTF8')),'hex'),encode(sha256(convert_to(en,'UTF8')),'hex')
 from (values('ci-terms-v1','terms','Zkušební podmínky V1','Synthetic terms V1'),('ci-rights-v1','consumer_rights','Zkušební práva V1','Synthetic rights V1')) d(rev,kind,cs,en);
end $$;
select pg_sleep(1.1);
set role service_role;
do $$
declare u uuid:='c3100000-0000-4000-8000-000000000001'; other uuid:='c3100000-0000-4000-8000-000000000002'; k text; l text; o jsonb; r jsonb; q uuid;
begin
 foreach k in array array['c3-credit','c3-support','c3-stale','c3-rollback','c3-cancel'] loop
  l:=case when k='c3-support' then 'en' else 'cs' end; o:=public.ci_qr_contract_offer(k='c3-support');
  r:=public.artales_prepare_qr_contract_review(u,k,l,o); q:=(r->'review'->>'review_id')::uuid;
  if r->>'code' is distinct from 'review_prepared' or r->'review'->'merchant'->>'legalForm' is distinct from 'sole-trader'
   or r->'review'->>'early_supply' is distinct from 'not_requested' or r->'review'->'offer' is distinct from o
   or r->'review'->'terms'->>'content' is distinct from (case when l='en' then 'Synthetic terms V1' else 'Zkušební podmínky V1' end)
   or r->'review'->'terms'->>'sha256' is distinct from encode(sha256(convert_to(r->'review'->'terms'->>'content','UTF8')),'hex')
   or r->'review'->>'binding_action_text' is distinct from (case when l='en' then 'Order with obligation to pay' else 'Objednávka zavazující k platbě' end)
   or (r->'review'->>'expires_at')::timestamptz-(r->'review'->>'prepared_at')::timestamptz<>interval '30 minutes'
   or public.artales_prepare_qr_contract_review(u,k,l,o) is distinct from r
   or public.artales_read_own_qr_contract_review(u,q) is distinct from r
   or public.artales_read_own_qr_contract_review(other,q)->>'code' is distinct from 'review_unavailable'
   then raise exception 'Malformed review or recovery: %',r; end if;
 end loop;
 if public.artales_prepare_qr_contract_review('c2400000-0000-4000-8000-000000000005','c2c-support-1','cs',public.ci_qr_contract_offer(true))->>'code' is distinct from 'historical_evidence_unavailable'
  or public.artales_prepare_qr_contract_review(u,'c3-credit','en',public.ci_qr_contract_offer())->>'code' is distinct from 'request_conflict'
  or public.artales_prepare_qr_contract_review(u,'c3-invalid','cs',public.ci_qr_contract_offer()||'{"credit_amount":null}')->>'code' is distinct from 'invalid_review'
  or public.artales_prepare_qr_contract_review('c3100000-0000-4000-8000-000000000003','c3-incomplete','cs',public.ci_qr_contract_offer())->>'code' is distinct from 'invalid_account'
  or public.artales_prepare_qr_contract_review('c3100000-0000-4000-8000-000000000004','c3-inactive','cs',public.ci_qr_contract_offer())->>'code' is distinct from 'invalid_account'
  or exists(select 1 from public.orders where metadata->>'idempotency_key' like 'c3-%') then raise exception 'Invalid review created order'; end if;
end $$;
-- Confirm in a later transaction. Affirmative evidence is not payment or supply.
do $$
declare u uuid:='c3100000-0000-4000-8000-000000000001'; other uuid:='c3100000-0000-4000-8000-000000000002'; q artales_legal_private.qr_reviews%rowtype; r jsonb; ev jsonb; oid uuid; k text;
begin
 foreach k in array array['c3-credit','c3-support','c3-cancel'] loop
  select * into strict q from artales_legal_private.qr_reviews where request_key=k;
  if public.artales_confirm_qr_contract_review(other,q.id,q.review_digest,q.offer,true,true)->>'code' is distinct from 'review_unavailable'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,false,true)->>'code' is distinct from 'invalid_confirmation'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,false)->>'code' is distinct from 'invalid_confirmation'
   or public.artales_confirm_qr_contract_review(u,q.id,repeat('0',64),q.offer,true,true)->>'code' is distinct from 'stale_review'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer||'{"title":"changed"}',true,true)->>'code' is distinct from 'stale_review' then raise exception 'Invalid affirmation accepted'; end if;
  r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true); oid:=(r->>'order_id')::uuid;
  ev:=public.artales_read_own_qr_contract_evidence(u,oid);
  if r->>'code' is distinct from 'order_confirmed' or r->>'review_id' is distinct from q.id::text or r->>'review_digest' is distinct from q.review_digest
   or r->'offer' is distinct from q.offer or r->>'locale' is distinct from q.locale or r->>'request_key' is distinct from q.request_key
   or ev->>'code' is distinct from 'order_confirmation_recorded' or ev->>'evidence_id' is distinct from r->>'evidence_id'
   or ev->'review'->>'review_digest' is distinct from q.review_digest or ev ? 'paid_at' or ev ? 'seller_accepted_at' or ev ? 'delivered_at'
   or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true) is distinct from r
   or public.artales_prepare_qr_contract_review(u,q.request_key,q.locale,q.offer) is distinct from r
   or public.artales_prepare_qr_contract_review(u,q.request_key,case when q.locale='cs' then 'en' else 'cs' end,q.offer||jsonb_build_object('title','new current label','amount_cents',(q.offer->>'amount_cents')::integer+100,'base_eur_cents',(q.offer->>'base_eur_cents')::integer+case when q.offer->>'currency'='EUR' then 100 else 0 end)) is distinct from r
   or public.artales_prepare_qr_contract_review(u,q.request_key,q.locale,q.offer||'{"package_code":"different"}')->>'code' is distinct from 'request_conflict'
   or public.artales_read_own_qr_contract_review(u,q.id) is distinct from r
   or public.artales_read_own_qr_contract_evidence(other,oid)->>'code' is distinct from 'order_not_found'
   or not exists(select 1 from public.orders where id=oid and status='pending_payment' and payment_status='pending')
   or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
   then raise exception 'Invalid legal evidence or premature effect: % %',r,ev; end if;
 end loop;
end $$;
-- Legacy service RPC still works internally, but a new direct call cannot commit without evidence.
do $$
begin
 begin
  perform public.artales_create_manual_qr_order('c3100000-0000-4000-8000-000000000001','c3-bypass','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  set constraints all immediate;
  raise exception 'Expected deferred legal evidence fence';
 exception when check_violation then if sqlerrm<>'New QR order requires atomic legal evidence' then raise; end if; end;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'='c3-bypass') or exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'='c3-bypass') then raise exception 'Bypass left records'; end if;
end $$;
reset role;
-- Failure at the final evidence insert must roll back the canonical order/intent/item.
create function public.ci_fail_qr_contract() returns trigger language plpgsql set search_path=pg_catalog as $$ begin raise exception 'CI final evidence failure' using errcode='23514'; end $$;
create trigger ci_fail_qr_contract before insert on artales_legal_private.qr_confirmations for each row execute function public.ci_fail_qr_contract();
set role service_role;
do $$
declare q artales_legal_private.qr_reviews%rowtype;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-rollback';
 begin perform public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true); raise exception 'Expected rollback';
 exception when check_violation then if sqlerrm<>'CI final evidence failure' then raise; end if; end;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key)
  or exists(select 1 from public.purchase_intents where metadata->>'idempotency_key'=q.request_key)
  or exists(select 1 from artales_legal_private.qr_confirmations where review_id=q.id) then raise exception 'Partial confirmation survived'; end if;
end $$;
reset role;
drop trigger ci_fail_qr_contract on artales_legal_private.qr_confirmations;
drop function public.ci_fail_qr_contract();

-- The future merchant is a new version, not an edit of history.
do $$ declare at_time timestamptz:=clock_timestamp()+interval '1 second'; begin
 begin update artales_legal_private.merchant_versions set snapshot=snapshot||'{"brand":"rewritten"}' where id='ci-merchant-v1'; raise exception 'Merchant edit allowed'; exception when check_violation then null; end;
 begin update artales_legal_private.document_releases set cs_content='changed' where revision_id='ci-terms-v1'; raise exception 'Document edit allowed'; exception when check_violation then null; end;
 insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-v2','{"id":"ci-merchant-v2","brand":"Synthetic","legalName":"CI seller two","legalForm":"company","registrationNumber":"00000001","street":"Synthetic 2","postalCode":"000 00","city":"Test","countryCode":"CZ","email":"ci2@example.invalid","phone":"+420 000 000 001"}');
 insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,previous_revision_id,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 select rev,kind,'ci-merchant-v2',prior,at_time,cs,en,encode(sha256(convert_to(cs,'UTF8')),'hex'),encode(sha256(convert_to(en,'UTF8')),'hex')
 from (values('ci-terms-v2','terms','ci-terms-v1','Zkušební podmínky V2','Synthetic terms V2'),('ci-rights-v2','consumer_rights','ci-rights-v1','Zkušební práva V2','Synthetic rights V2')) d(rev,kind,prior,cs,en);
end $$;
select pg_sleep(1.1);
set role service_role;
do $$
declare u uuid:='c3100000-0000-4000-8000-000000000001'; a uuid:='c1000000-0000-4000-8000-000000000001'; q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype; r jsonb; ev jsonb; k text;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-stale';
 if public.artales_read_own_qr_contract_review(u,q.id)->>'code' is distinct from 'stale_review' or public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true)->>'code' is distinct from 'stale_review' then raise exception 'Expired release still confirmable'; end if;
 r:=public.artales_prepare_qr_contract_review(u,'c3-concurrent','en',public.ci_qr_contract_offer());
 if r->'review'->'merchant'->>'legalForm' is distinct from 'company' or r->'review'->'terms'->>'content' is distinct from 'Synthetic terms V2' then raise exception 'New seller incorrect %',r; end if;
 foreach k in array array['c3-credit','c3-support','c3-cancel'] loop
  select * into strict q from artales_legal_private.qr_reviews where request_key=k;
  select * into strict c from artales_legal_private.qr_confirmations where review_id=q.id;
  ev:=public.artales_read_own_qr_contract_evidence(u,c.order_id);
  if ev->'review'->'merchant'->>'id' is distinct from 'ci-merchant-v1' or public.artales_read_own_qr_contract_review(u,q.id)->>'evidence_id' is distinct from c.id::text then raise exception 'Historical recovery lost'; end if;
  -- Deliberately enter the trusted C1 scope in this synthetic SQL to prove the NEW guard, not just C1.
  perform set_config('application_name','artales_c1_qr_rpc_scope',true);
  begin update public.orders set total_amount_cents=total_amount_cents+1 where id=c.order_id; set constraints all immediate; raise exception 'Expected immutable price';
  exception when check_violation then if sqlerrm<>'Confirmed QR order terms immutable' then raise; end if; end;
  begin update public.order_items set title='changed' where order_id=c.order_id; set constraints all immediate; raise exception 'Expected immutable item';
  exception when check_violation then if sqlerrm<>'Confirmed QR order items immutable' then raise; end if; end;
  if k='c3-cancel' then
    r:=public.artales_manual_qr_pending_action(c.order_id,u,'user_cancel');
    if r->>'code' not in ('user_cancelled','cancelled') then raise exception 'Existing cancellation failed: %',r; end if;
  else
    r:=public.artales_fulfill_verified_payment(c.order_id,'manual_qr','ci-contract-payment-'||k,(q.offer->>'amount_cents')::integer,q.offer->>'currency',a);
    if r->>'code' is distinct from 'fulfilled' or public.artales_fulfill_verified_payment(c.order_id,'manual_qr','ci-contract-payment-'||k,(q.offer->>'amount_cents')::integer,q.offer->>'currency',a) is distinct from r then raise exception 'Existing payment/replay failed: %',r; end if;
    if (select count(*) from public.reader_credit_ledger where metadata->>'order_id'=c.order_id::text and source='purchase')<>(case when k='c3-credit' then 1 else 0 end) then raise exception 'Unexpected credit issuance'; end if;
  end if;
  if k='c3-credit' then
    r:=public.artales_open_economic_correction(c.order_id,a,'admin_error');
    if r->>'code' is distinct from 'internal_corrected' or public.artales_open_economic_correction(c.order_id,a,'admin_error') is distinct from r then raise exception 'Existing correction/replay failed: %',r; end if;
  end if;
  perform set_config('TimeZone','America/New_York',true);
  if public.artales_read_own_qr_contract_evidence(u,c.order_id) is distinct from ev then raise exception 'Lifecycle or timezone rewrote legal evidence'; end if;
  perform set_config('TimeZone','UTC',true);
 end loop;
end $$;
reset role;
-- Exercise time expiry without waiting 30 minutes. Only an unconfirmed
-- synthetic row is adjusted inside a transaction which is rolled back.
set role service_role;
select public.artales_prepare_qr_contract_review('c3100000-0000-4000-8000-000000000002','c3-expired','cs',public.ci_qr_contract_offer());
reset role;
begin;
alter table artales_legal_private.qr_reviews disable trigger artales_legal_no_rewrite;
update artales_legal_private.qr_reviews set expires_at=clock_timestamp()-interval '1 second' where request_key='c3-expired';
alter table artales_legal_private.qr_reviews enable trigger artales_legal_no_rewrite;
set local role service_role;
do $$ declare q artales_legal_private.qr_reviews%rowtype; begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-expired';
 if public.artales_read_own_qr_contract_review(q.user_id,q.id)->>'code' is distinct from 'stale_review'
  or public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true)->>'code' is distinct from 'stale_review'
  or exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key) then raise exception 'Expired review accepted'; end if;
end $$;
rollback;
-- Synthetic non-QR write by browser-role fixture must not consult private evidence.
begin;
create policy ci_c3_ordinary_order on public.orders for all to authenticated using(provider='ci-other') with check(provider='ci-other');
create policy ci_c3_ordinary_item on public.order_items for all to authenticated using(true) with check(true);
set local role authenticated;
insert into public.orders(id,provider,currency,status,payment_status) values('c3100000-0000-4000-8000-000000000010','ci-other','EUR','draft','not_started');
insert into public.order_items(order_id,product_type,title) values('c3100000-0000-4000-8000-000000000010','support','Synthetic other provider');
set constraints all immediate;
rollback;
-- Verify existing ON DELETE SET NULL contract in disposable fixture only.
set role service_role;
select public.artales_prepare_qr_contract_review('c3100000-0000-4000-8000-000000000005','c3-retention','cs',public.ci_qr_contract_offer());
do $$ declare q artales_legal_private.qr_reviews%rowtype; r jsonb; begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-retention';
 r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'Retention fixture confirm failed: %',r; end if;
 begin update public.orders set user_id=null where id=(r->>'order_id')::uuid; set constraints all immediate; raise exception 'Arbitrary owner detach accepted'; exception when check_violation then null; end;
end $$;
reset role;
delete from public.profiles where id='c3100000-0000-4000-8000-000000000005';
set role service_role;
do $$ declare q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype; begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-retention';
 select * into strict c from artales_legal_private.qr_confirmations where review_id=q.id;
 if not exists(select 1 from public.orders where id=c.order_id and user_id is null) or public.artales_read_own_qr_contract_review(q.user_id,q.id)->>'code' is distinct from 'review_unavailable' then raise exception 'Existing FK cleanup or own read broken'; end if;
end $$;
reset role;
select 'PASS: C3 versioned bilingual evidence, no historical backfill, role gates, idempotency, rollback, merchant change, C1 payment/cancel and account FK behavior';
