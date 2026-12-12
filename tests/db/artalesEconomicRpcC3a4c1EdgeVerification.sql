-- Synthetic successor seller and documents, no backdated acceptance.
do $$
declare at timestamptz:=clock_timestamp()+interval '1 second';
begin
 insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-v2',
  '{"id":"ci-merchant-v2","brand":"Synthetic","legalName":"CI seller two","registrationNumber":"00000001","street":"Synthetic 2","postalCode":"000 00","city":"Test","countryCode":"CZ","email":"ci2@example.invalid","phone":"+420 000 000 001"}');
 insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,previous_revision_id,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 select rev,kind,'ci-merchant-v2',prior,at,cs,en,encode(sha256(convert_to(cs,'UTF8')),'hex'),encode(sha256(convert_to(en,'UTF8')),'hex')
 from (values('ci-terms-v2','terms','ci-terms-v1','Zkušební podmínky V2','Synthetic terms V2'),
 ('ci-rights-v2','consumer_rights','ci-rights-v1','Zkušební práva V2','Synthetic rights V2')) d(rev,kind,prior,cs,en);
end $$;
select pg_sleep(1.1);
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';a uuid:='c1000000-0000-4000-8000-000000000001';
 q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype; r jsonb; old_evidence jsonb;
begin
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-stale-doc';
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'code' is distinct from 'stale_review' or exists(select 1 from public.orders where metadata->>'idempotency_key'=q.request_key)
   then raise exception 'Superseded review accepted'; end if;
 r:=public.artales_prepare_qr_contract_review(u,'legal-v2','cs',public.ci_qr_review_offer());
 if r->>'code' is distinct from 'review_prepared' or r->'review'->'merchant'->>'id' is distinct from 'ci-merchant-v2'
   or r->'review'->'terms'->>'content' is distinct from 'Zkušební podmínky V2' then raise exception 'New release missing: %',r; end if;
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-valid-one';
 select * into strict c from artales_legal_private.qr_confirmations where review_id=q.id;
 old_evidence:=public.artales_read_own_qr_contract_evidence(u,c.order_id);
 if old_evidence->'review'->'merchant'->>'id' is distinct from 'ci-merchant-v1'
   or old_evidence->'review'->'terms'->>'content' is distinct from 'Zkušební podmínky V1'
   or old_evidence->'review'->'consumer_rights'->>'id' is distinct from 'ci-rights-v1:cs'
   then raise exception 'Historical seller or documents rewritten'; end if;
 r:=public.artales_confirm_qr_contract_review(u,q.id,q.review_digest,q.offer,true,true);
 if r->>'evidence_id' is distinct from c.id::text then raise exception 'Historical replay invalid after new release'; end if;
 begin
   update public.orders set total_amount_cents=total_amount_cents+1 where id=c.order_id;
   set constraints all immediate;
   raise exception 'Expected immutable agreed money terms';
 exception when check_violation then if sqlerrm<>'Confirmed QR order terms immutable' then raise; end if; end;
 begin
   update public.order_items set title='changed' where order_id=c.order_id;
   set constraints all immediate;
   raise exception 'Expected immutable agreed item terms';
 exception when check_violation then if sqlerrm<>'Confirmed QR order items immutable' then raise; end if; end;
 r:=public.artales_fulfill_verified_payment(c.order_id,'manual_qr','ci-legal-verified-payment',500,'EUR',a);
 if r->>'code' is distinct from 'fulfilled' then raise exception 'Existing verified fulfillment failed: %',r; end if;
 if public.artales_read_own_qr_contract_evidence(u,c.order_id) is distinct from old_evidence then raise exception 'Payment rewrote acceptance evidence'; end if;
 raise notice 'PASS: stale release, historical seller and exact content, immutable order terms, verified fulfillment separate';
end $$;
reset role;
drop function public.ci_qr_review_offer();
