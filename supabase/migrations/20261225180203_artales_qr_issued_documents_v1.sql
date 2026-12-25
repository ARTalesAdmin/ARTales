-- C3a.3: sealed contract confirmation and verified-payment receipt.
-- Additive, single atomic statement; no release admission or historical retrofit.
DO $artales_c3_documents_atomic$
BEGIN
set local lock_timeout='5s';
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261225170506') then
 raise exception 'C3a.3 requires applied C3a.2';
end if;
lock table artales_legal_private.qr_confirmations,public.orders in share row exclusive mode;
-- C3a.2 was deployed with purchases closed. Do not silently reinterpret any
-- existing submission evidence as seller acceptance if that assumption changes.
if exists(select 1 from artales_legal_private.qr_confirmations) then
 raise exception 'Existing QR contractual evidence requires explicit reconciliation before C3a.3';
end if;

create table artales_legal_private.qr_issued_documents (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references artales_legal_private.qr_confirmations(order_id),
 kind text not null check(kind in ('contract_confirmation','payment_receipt')),
 locale text not null check(locale in ('cs','en')),
 format_version text not null check(format_version='artales-qr-document-v1'),
 issued_at timestamptz not null check(isfinite(issued_at)),
 content text not null check(length(content) between 1 and 520000),
 content_sha256 text not null check(content_sha256=encode(sha256(convert_to(content,'UTF8')),'hex')),
 unique(order_id,kind)
);
alter table artales_legal_private.qr_issued_documents enable row level security;
revoke all on artales_legal_private.qr_issued_documents from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_issued_documents to service_role;
create trigger artales_legal_no_rewrite before update or delete on artales_legal_private.qr_issued_documents
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_legal_no_truncate before truncate on artales_legal_private.qr_issued_documents
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Stable text renderer runs inside the existing database transaction.
-- Consumers receive sealed UTF-8 bytes, not a reconstruction from current
-- merchant, locale, policy, account or payment state.
create function artales_legal_private.qr_document_seller_v1(m jsonb, cs boolean) returns text
 language sql immutable security invoker set search_path=pg_catalog as $$
 select concat_ws(E'\n',
   case when cs then 'Prodávající: ' else 'Seller: ' end || (m->>'legalName') || ' (' || (m->>'brand') || ')',
   case when cs then 'IČO: ' else 'Business ID: ' end || (m->>'registrationNumber'),
   (m->>'street') || ', ' || (m->>'postalCode') || ' ' || (m->>'city') || ', ' || (m->>'countryCode'),
   (m->>'email') || ' · ' || (m->>'phone'),
   case when cs then 'Verze prodávajícího: ' else 'Seller version: ' end || (m->>'id'))
$$;
create function artales_legal_private.qr_document_amount_v1(o jsonb) returns text
 language sql immutable security invoker set search_path=pg_catalog as $$
 select ((o->>'amount_cents')::numeric/100)::numeric(14,2)::text || ' ' || (o->>'currency')
$$;

-- Private trigger authority: the existing C3 confirmation insert is already
-- constrained to a newly created, matching order and affirmative actions.
-- No PUBLIC, browser or service-role execution or INSERT privilege on sealed
-- documents. Fixed search_path and no dynamic SQL.
create function artales_legal_private.issue_qr_contract_v1() returns trigger
 language plpgsql security definer set search_path=pg_catalog set timezone='UTC' as $$
declare q artales_legal_private.qr_reviews%rowtype; review jsonb; body text; cs boolean; did uuid:=gen_random_uuid();
begin
 select * into strict q from artales_legal_private.qr_reviews where id=new.review_id;
 review:=artales_legal_private.qr_review_display(new.review_id);
 if review is null or not artales_legal_private.qr_order_matches_review(new.order_id,new.review_id) then
  raise exception 'C3a.3 missing canonical review';
 end if;
 cs:=q.locale='cs';
 body:=concat_ws(E'\n',
  case when cs then 'ARTales | Potvrzení objednávky a uzavření smlouvy' else 'ARTales | Order and contract confirmation' end,
  case when cs then 'Dokument: ' else 'Document: ' end || did::text,
  case when cs then 'Objednávka: ' else 'Order: ' end || new.order_id::text,
  case when cs then 'Přijata a potvrzena (UTC): ' else 'Accepted and confirmed (UTC): ' end || new.confirmed_at::text,
  '',
  artales_legal_private.qr_document_seller_v1(q.bundle->'merchant',cs),
  '',
  case when cs then 'ARTales přijímá vaši objednávku za potvrzených podmínek.' else 'ARTales accepts your order on the confirmed terms.' end,
  case when cs then 'Produkt: ' else 'Product: ' end || (q.offer->>'title'),
  case when cs then 'Celková cena: ' else 'Total price: ' end || artales_legal_private.qr_document_amount_v1(q.offer),
  case when q.offer->>'kind'='credit_topup' then 'AT: ' || (q.offer->>'credit_amount')
   else case when cs then 'Podpora ARTales (bez připsání AT).' else 'Support for ARTales (no AT issued).' end end,
  case when cs then 'Země: ' else 'Country: ' end || (q.offer->>'country'),
  case when cs then 'Platba: bankovní převod (QR); čeká na ověření.' else 'Payment: bank transfer (QR); awaiting verification.' end,
  case when cs then 'Toto není doklad o přijetí platby. Předčasné plnění nebylo vyžádáno.' else 'This is not a payment receipt. Early supply was not requested.' end,
  '', q.terms_action_text, q.binding_action_text,
  case when cs then 'Podmínky: ' else 'Terms: ' end || (review->'terms'->>'id'),
  review->'terms'->>'content',
  '',
  case when cs then 'Práva zákazníka: ' else 'Consumer rights: ' end || (review->'consumer_rights'->>'id'),
  review->'consumer_rights'->>'content') || E'\n';
 insert into artales_legal_private.qr_issued_documents(id,order_id,kind,locale,format_version,issued_at,content,content_sha256)
 values(did,new.order_id,'contract_confirmation',q.locale,'artales-qr-document-v1',new.confirmed_at,body,encode(sha256(convert_to(body,'UTF8')),'hex'));
 return new;
end $$;
create trigger artales_issue_qr_contract_v1 after insert on artales_legal_private.qr_confirmations
 for each row execute function artales_legal_private.issue_qr_contract_v1();

-- Issue a receipt only on a real canonical C1 transition, in the same
-- transaction as payment verification and fulfillment, never on report/cancel.
-- Already-issued receipts remain historical evidence after corrections.
create function artales_legal_private.issue_qr_receipt_v1() returns trigger
 language plpgsql security definer set search_path=pg_catalog set timezone='UTC' as $$
declare q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype;
 a artales_legal_private.qr_issued_documents%rowtype; payment jsonb; result jsonb; body text; cs boolean;
 did uuid:=gen_random_uuid(); now_at timestamptz:=clock_timestamp(); verified_at timestamptz;
begin
 if new.provider is distinct from 'manual_qr' or new.status is distinct from 'fulfilled'
  or new.payment_status is distinct from 'paid' or old.status='fulfilled' then return new; end if;
 select * into c from artales_legal_private.qr_confirmations where order_id=new.id;
 if not found then return new; end if; -- legacy orders: never invent evidence
 select * into strict q from artales_legal_private.qr_reviews where id=c.review_id;
 select * into strict a from artales_legal_private.qr_issued_documents where order_id=new.id and kind='contract_confirmation';
 payment:=new.metadata->'economic_payment_v1'; result:=new.metadata->'economic_fulfillment_v1';
 verified_at:=(new.metadata->>'payment_verified_at')::timestamptz;
 if current_setting('application_name',true) is distinct from 'artales_c1_qr_rpc_scope'
  or not artales_legal_private.qr_order_matches_review(new.id,c.review_id)
  or verified_at is null or verified_at<>new.fulfilled_at or verified_at<c.confirmed_at
  or new.provider_payment_id is null or new.paid_at is null
  or payment->>'verification_method' is distinct from 'admin_attestation'
  or payment->>'order_id' is distinct from new.id::text
  or payment->>'provider' is distinct from new.provider
  or payment->>'amount_minor' is distinct from new.total_amount_cents::text
  or payment->>'currency' is distinct from new.currency
  or payment->'received_at' is distinct from 'null'::jsonb
  or result->>'ok' is distinct from 'true' or result->>'code' is distinct from 'fulfilled'
  or result->>'order_id' is distinct from new.id::text
  or result->>'issued_at_credit' is distinct from coalesce(q.offer->>'credit_amount','0')
  or (q.offer->>'kind'='credit_topup' and not exists(
   select 1 from public.reader_credit_ledger l where l.id::text=result->>'emission_id'
   and l.metadata->>'order_id'=new.id::text and l.user_id=q.user_id
   and l.credit_type='at_credit' and l.source='purchase' and l.amount=(q.offer->>'credit_amount')::int))
  then raise exception 'C3a.3 receipt requires canonical verified payment'; end if;
 cs:=q.locale='cs';
 body:=concat_ws(E'\n',
  case when cs then 'ARTales | Doklad o ověřené platbě' else 'ARTales | Verified payment receipt' end,
  case when cs then 'Dokument: ' else 'Document: ' end || did::text,
  case when cs then 'Objednávka: ' else 'Order: ' end || new.id::text,
  case when cs then 'Potvrzení smlouvy: ' else 'Contract confirmation: ' end || a.id::text,
  case when cs then 'Vystaveno (UTC): ' else 'Issued (UTC): ' end || now_at::text,
  case when cs then 'Platba ručně ověřena (UTC): ' else 'Payment manually verified (UTC): ' end || verified_at::text,
  case when cs then 'Datum skutečného přijetí bankou nebylo samostatně zaznamenáno.' else 'The actual bank receipt date was not separately recorded.' end,
  '',artales_legal_private.qr_document_seller_v1(q.bundle->'merchant',cs),'',
  case when cs then 'Produkt: ' else 'Product: ' end || (q.offer->>'title'),
  case when cs then 'Ověřená částka: ' else 'Verified amount: ' end || artales_legal_private.qr_document_amount_v1(q.offer),
  case when q.offer->>'kind'='credit_topup' then
   case when cs then 'Připsáno AT: ' else 'AT added: ' end || (q.offer->>'credit_amount')
   else case when cs then 'Podpora ARTales (bez připsání AT).' else 'Support for ARTales (no AT issued).' end end,
  case when cs then 'Doklad zachycuje původní ověření; případné pozdější korekce nejsou jeho přepisem.' else 'This receipt records the original verification; subsequent corrections do not rewrite it.' end) || E'\n';
 insert into artales_legal_private.qr_issued_documents(id,order_id,kind,locale,format_version,issued_at,content,content_sha256)
 values(did,new.id,'payment_receipt',q.locale,'artales-qr-document-v1',now_at,body,encode(sha256(convert_to(body,'UTF8')),'hex'));
 return new;
end $$;
create trigger artales_issue_qr_receipt_v1 after update on public.orders
 for each row execute function artales_legal_private.issue_qr_receipt_v1();

-- Service-only account metadata read and exact byte download. No write,
-- historical inference, cross-account exposure or delivery claim.
create function public.artales_list_own_qr_issued_documents(p_user_id uuid) returns jsonb
 language sql stable security invoker set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(jsonb_build_object('order_id',d.order_id,'kind',d.kind) order by d.order_id,d.kind),'[]'::jsonb)
 from artales_legal_private.qr_issued_documents d
 join public.orders o on o.id=d.order_id and o.user_id=p_user_id
 join public.profiles p on p.id=o.user_id and p.is_active and p.profile_completed_at is not null
 join artales_legal_private.qr_confirmations c on c.order_id=o.id
 join artales_legal_private.qr_reviews q on q.id=c.review_id and q.user_id=p_user_id
$$;
create function public.artales_read_own_qr_issued_document(p_user_id uuid,p_order_id uuid,p_kind text) returns jsonb
 language sql stable security invoker set search_path=pg_catalog as $$
 select coalesce((select jsonb_build_object('order_id',d.order_id,'kind',d.kind,'locale',d.locale,
  'content',d.content,'sha256',d.content_sha256,'format_version',d.format_version)
 from artales_legal_private.qr_issued_documents d
 join public.orders o on o.id=d.order_id and o.user_id=p_user_id
 join public.profiles p on p.id=o.user_id and p.is_active and p.profile_completed_at is not null
 join artales_legal_private.qr_confirmations c on c.order_id=o.id
 join artales_legal_private.qr_reviews q on q.id=c.review_id and q.user_id=p_user_id
 where d.order_id=p_order_id and d.kind=p_kind),jsonb_build_object('code','document_unavailable'))
$$;
revoke execute on function artales_legal_private.qr_document_seller_v1(jsonb,boolean),
 artales_legal_private.qr_document_amount_v1(jsonb),artales_legal_private.issue_qr_contract_v1(),
 artales_legal_private.issue_qr_receipt_v1() from public,anon,authenticated,service_role;
revoke execute on function public.artales_list_own_qr_issued_documents(uuid),
 public.artales_read_own_qr_issued_document(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.artales_list_own_qr_issued_documents(uuid),
 public.artales_read_own_qr_issued_document(uuid,uuid,text) to service_role;
END;
$artales_c3_documents_atomic$;
