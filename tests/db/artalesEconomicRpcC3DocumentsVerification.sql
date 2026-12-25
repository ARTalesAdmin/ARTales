-- Only disposable synthetic C3 fixtures, after C3Verification.sql.
do $$
declare role_name text; t regclass:='artales_legal_private.qr_issued_documents'; f regprocedure;
begin
 if not (select relrowsecurity from pg_class where oid=t) then raise exception 'Missing document RLS'; end if;
 foreach role_name in array array['anon','authenticated','service_role'] loop
  if has_table_privilege(role_name,t,'INSERT,UPDATE,DELETE,TRUNCATE') then raise exception 'Document writer grant escaped'; end if;
  if role_name<>'service_role' and has_table_privilege(role_name,t,'SELECT') then raise exception 'Browser can read private documents'; end if;
  foreach f in array array['artales_legal_private.issue_qr_contract_v1()'::regprocedure,'artales_legal_private.issue_qr_receipt_v1()'::regprocedure] loop
   if has_function_privilege(role_name,f,'EXECUTE') then raise exception 'Document trigger callable directly'; end if;
  end loop;
 end loop;
 foreach f in array array['public.artales_list_own_qr_issued_documents(uuid)'::regprocedure,'public.artales_read_own_qr_issued_document(uuid,uuid,text)'::regprocedure] loop
  if has_function_privilege('anon',f,'EXECUTE') or has_function_privilege('authenticated',f,'EXECUTE') or not has_function_privilege('service_role',f,'EXECUTE') or (select prosecdef from pg_proc where oid=f) then raise exception 'Bad document RPC grants'; end if;
 end loop;
 if (select count(*) from artales_legal_private.qr_issued_documents where kind='contract_confirmation')<>4
  or (select count(*) from artales_legal_private.qr_issued_documents where kind='payment_receipt')<>2 then raise exception 'Unexpected document count'; end if;
 begin update artales_legal_private.qr_issued_documents set content=content||'tamper'; raise exception 'Mutable document'; exception when check_violation then null; end;
end $$;
set role service_role;
do $$
declare u uuid:='c3100000-0000-4000-8000-000000000001'; other uuid:='c3100000-0000-4000-8000-000000000002'; c artales_legal_private.qr_confirmations%rowtype;
 a jsonb; p jsonb; k text; l text; idx jsonb;
begin
 foreach k in array array['c3-credit','c3-support','c3-cancel'] loop
  select c1.* into strict c from artales_legal_private.qr_confirmations c1 join artales_legal_private.qr_reviews q on q.id=c1.review_id where q.request_key=k;
  a:=public.artales_read_own_qr_issued_document(u,c.order_id,'contract_confirmation');
  p:=public.artales_read_own_qr_issued_document(u,c.order_id,'payment_receipt');
  l:=case when k='c3-support' then 'en' else 'cs' end;
  if a->>'locale' is distinct from l or a->>'sha256' is distinct from encode(sha256(convert_to(a->>'content','UTF8')),'hex')
   or strpos(a->>'content',case when l='en' then 'Synthetic terms V1' else 'Zkušební podmínky V1' end)=0
   or strpos(a->>'content','ci-merchant-v1')=0
   or strpos(a->>'content','ci-merchant-v2')>0
   or public.artales_read_own_qr_issued_document(other,c.order_id,'contract_confirmation')->>'code' is distinct from 'document_unavailable'
   or (k='c3-cancel' and p->>'code' is distinct from 'document_unavailable')
   or (k<>'c3-cancel' and (p->>'locale' is distinct from l or p->>'sha256' is distinct from encode(sha256(convert_to(p->>'content','UTF8')),'hex')
      or strpos(p->>'content','ci-merchant-v1')=0 or strpos(p->>'content',case when l='cs' then 'nebylo samostatně zaznamenáno' else 'not separately recorded' end)=0)) then raise exception 'Incorrect immutable document: %',k;end if;
  perform set_config('TimeZone','America/New_York',true);
  if public.artales_read_own_qr_issued_document(u,c.order_id,'contract_confirmation') is distinct from a
   or public.artales_read_own_qr_issued_document(u,c.order_id,'payment_receipt') is distinct from p then raise exception 'Timezone changed sealed bytes'; end if;
 end loop;
 idx:=public.artales_list_own_qr_issued_documents(u);
 if public.artales_read_own_qr_issued_document('c1000000-0000-4000-8000-000000000002','c1400000-0000-4000-8000-000000000002','payment_receipt')->>'code' is distinct from 'document_unavailable'
  or jsonb_array_length(idx)<>5 or jsonb_array_length(public.artales_list_own_qr_issued_documents(other))<>0
  or jsonb_array_length(public.artales_list_own_qr_issued_documents('c3100000-0000-4000-8000-000000000005'))<>0 then raise exception 'Invalid document ownership index'; end if;
end $$;
reset role;
-- Explicitly simulate a failed final write. It must roll back the entire
-- confirmation/issuance and later payment/AT transaction, not just a receipt.
set role service_role;
select public.artales_prepare_qr_contract_review('c3100000-0000-4000-8000-000000000002','c3-doc-retry','en',public.ci_qr_contract_offer());
reset role;
create function public.ci_fail_issued_document() returns trigger language plpgsql set search_path=pg_catalog as $$ begin raise exception 'CI issued document failure' using errcode='23514'; end $$;
create trigger ci_fail_issued_document before insert on artales_legal_private.qr_issued_documents for each row execute function public.ci_fail_issued_document();
set role service_role;
do $$ declare q artales_legal_private.qr_reviews%rowtype;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-doc-retry';
 begin perform public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true); raise exception 'Expected document write failure';
 exception when check_violation then if sqlerrm<>'CI issued document failure' then raise; end if; end;
 if exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key)
  or exists(select 1 from artales_legal_private.qr_confirmations where review_id=q.id) then raise exception 'Failed contract left partial order';end if;
end $$;
reset role;
drop trigger ci_fail_issued_document on artales_legal_private.qr_issued_documents;
set role service_role;
do $$ declare q artales_legal_private.qr_reviews%rowtype; r jsonb; oid uuid;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-doc-retry';
 r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true); oid:=(r->>'order_id')::uuid;
 if r->>'code' is distinct from 'order_confirmed' then raise exception 'Confirm retry failed';end if;
 r:=public.artales_manual_qr_pending_action(oid,q.user_id,'user_report');
 if r->>'code' is distinct from 'payment_reported' then raise exception 'Payment report failed: %',r; end if;
 r:=public.artales_manual_qr_pending_action(oid,q.user_id,'user_report');
 if r->>'code' is distinct from 'payment_reported'
  or public.artales_read_own_qr_issued_document(q.user_id,oid,'payment_receipt')->>'code' is distinct from 'document_unavailable'
  or not exists(select 1 from public.orders where id=oid and payment_status='pending' and metadata ? 'user_reported_paid_at')
  then raise exception 'User report treated as verified payment'; end if;
end $$;
reset role;
create trigger ci_fail_issued_document before insert on artales_legal_private.qr_issued_documents for each row execute function public.ci_fail_issued_document();
set role service_role;
do $$ declare q artales_legal_private.qr_reviews%rowtype; oid uuid; a uuid:='c1000000-0000-4000-8000-000000000001';
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-doc-retry';
 select order_id into strict oid from artales_legal_private.qr_confirmations where review_id=q.id;
 begin perform public.artales_fulfill_verified_payment(oid,'manual_qr','ci-c3-doc-retry',500,'EUR',a); raise exception 'Expected document write failure';
 exception when check_violation then if sqlerrm<>'CI issued document failure' then raise; end if; end;
 if not exists(select 1 from public.orders where id=oid and payment_status='pending')
  or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=oid::text)
  or public.artales_read_own_qr_issued_document(q.user_id,oid,'payment_receipt')->>'code' is distinct from 'document_unavailable'
  then raise exception 'Failed receipt left payment/AT effect';end if;
end $$;
reset role;
drop trigger ci_fail_issued_document on artales_legal_private.qr_issued_documents;
drop function public.ci_fail_issued_document();
set role service_role;
do $$ declare q artales_legal_private.qr_reviews%rowtype; oid uuid; a uuid:='c1000000-0000-4000-8000-000000000001'; r jsonb; receipt jsonb;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='c3-doc-retry';
 select order_id into strict oid from artales_legal_private.qr_confirmations where review_id=q.id;
 r:=public.artales_fulfill_verified_payment(oid,'manual_qr','ci-c3-doc-retry',500,'EUR',a);
 receipt:=public.artales_read_own_qr_issued_document(q.user_id,oid,'payment_receipt');
 if r->>'code' is distinct from 'fulfilled' or public.artales_fulfill_verified_payment(oid,'manual_qr','ci-c3-doc-retry',500,'EUR',a) is distinct from r
  or public.artales_read_own_qr_issued_document(q.user_id,oid,'payment_receipt') is distinct from receipt
  or receipt->>'kind' is distinct from 'payment_receipt'
  or (select count(*) from artales_legal_private.qr_issued_documents where order_id=oid)<>2
  or (select count(*) from public.reader_credit_ledger where metadata->>'order_id'=oid::text and source='purchase')<>1
  then raise exception 'Payment retry or receipt duplicate';end if;
end $$;
reset role;
select 'PASS: C3a.3 exact sealed contract, verified receipts, owner isolation, legacy denial, report-only, atomic rollback and retry';
