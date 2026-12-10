-- Only synthetic document releases, never copy production/customer records.
-- Both versions use literal CS/EN content and exact UTF-8 digests.
create function public.ci_qr_review_offer() returns jsonb language sql immutable as $$
 select '{"kind":"credit_topup","package_code":"credit_5","country":"DE","rail":"sepa_qr","currency":"EUR","amount_cents":500,"base_eur_cents":500,"credit_amount":5,"title":"Synthetic credit pack"}'::jsonb
$$;
grant execute on function public.ci_qr_review_offer() to service_role;
do $$
declare at timestamptz:=clock_timestamp()+interval '1 second';
begin
 insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-v1',
  '{"id":"ci-merchant-v1","brand":"Synthetic","legalName":"CI seller one","registrationNumber":"00000000","street":"Synthetic 1","postalCode":"000 00","city":"Test","countryCode":"CZ","email":"ci@example.invalid","phone":"+420 000 000 000"}');
 insert into artales_legal_private.document_releases(revision_id,kind,merchant_version,effective_at,cs_content,en_content,cs_sha256,en_sha256)
 select rev,kind,'ci-merchant-v1',at,cs,en,encode(sha256(convert_to(cs,'UTF8')),'hex'),encode(sha256(convert_to(en,'UTF8')),'hex')
 from (values('ci-terms-v1','terms','Zkušební podmínky V1','Synthetic terms V1'),
 ('ci-rights-v1','consumer_rights','Zkušební práva V1','Synthetic rights V1')) d(rev,kind,cs,en);
 if not exists(select 1 from pg_locks where locktype='advisory' and pid=pg_backend_pid()
   and classid=0 and objid=647128031 and objsubid=1 and mode='ExclusiveLock' and granted)
   then raise exception 'Document admission exclusive release fence missing'; end if;
end $$;
select pg_sleep(1.1);
