-- C3a.5b.4.2b: immutable customer TXT persistence, disposable PG17 only.
-- No migration, automatic delivery, PDF, account UI or supply authorization.
-- The trusted renderer is the authority for semantic rendering. SQL verifies
-- source identity, format, exact UTF-8 bytes/digests and append-only replay;
-- it does not pretend to independently execute the Node V1 renderer.
create table artales_legal_private.qr_communication_documents (
 queue_id uuid primary key references artales_legal_private.qr_communication_queue(id) on delete restrict,
 source_sha256 text not null check(source_sha256 ~ '^[a-f0-9]{64}$'),
 document_format text not null check(document_format in ('artales-qr-seller-acceptance-v1','artales-qr-payment-receipt-v1')),
 content_utf8 bytea not null check(octet_length(content_utf8) between 1 and 4194304),
 document_sha256 text generated always as (encode(sha256(content_utf8),'hex')) stored,
 materialized_at timestamptz not null check(isfinite(materialized_at))
);
alter table artales_legal_private.qr_communication_documents enable row level security;
revoke all on artales_legal_private.qr_communication_documents from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_communication_documents to service_role;
grant insert(queue_id,source_sha256,document_format,content_utf8) on artales_legal_private.qr_communication_documents to service_role;
create trigger artales_no_communication_document_rewrite before update or delete on artales_legal_private.qr_communication_documents
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_communication_document_truncate before truncate on artales_legal_private.qr_communication_documents
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

create function artales_legal_private.guard_qr_communication_document() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_communication_queue%rowtype;
begin
 select * into q from artales_legal_private.qr_communication_queue where id=new.queue_id;
 if not found or new.source_sha256 is distinct from q.source_sha256 or new.document_format is distinct from q.document_format
 then raise exception 'Communication document source mismatch' using errcode='23514'; end if;
 if new.content_utf8 is null or octet_length(new.content_utf8) not between 1 and 4194304
 then raise exception 'Communication document byte length invalid' using errcode='23514'; end if;
 -- PostgreSQL UTF-8 decode rejects invalid sequences and embedded NUL.
 perform convert_from(new.content_utf8,'UTF8');
 new.materialized_at:=clock_timestamp();
 if new.materialized_at<q.queued_at
 then raise exception 'Communication document time precedes queue' using errcode='23514'; end if;
 return new;
end $$;
create trigger artales_guard_qr_communication_document before insert on artales_legal_private.qr_communication_documents
 for each row execute function artales_legal_private.guard_qr_communication_document();
revoke execute on function artales_legal_private.guard_qr_communication_document() from public,anon,authenticated,service_role;

-- Server-only source read. Shape is the strict envelope of the V1 materializer.
-- No public browser permission, claim/dispatch or state change.
create function public.artales_read_qr_communication_source(p_queue_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select jsonb_build_object('id',q.id,'order_id',q.order_id,'recipient_user_id',q.recipient_user_id,
   'kind',q.kind,'acceptance_id',q.acceptance_id,'receipt_id',q.receipt_id,'locale',q.locale,
   'source_format',q.source_format,'document_format',q.document_format,
   'source_utf8_hex',encode(q.source_utf8,'hex'),'source_sha256',q.source_sha256,'queued_at',q.queued_at)
 from artales_legal_private.qr_communication_queue q where q.id=p_queue_id
$$;

-- Trusted server passes the output of the fixed renderer, not browser text.
-- Same source + same bytes returns the same committed record, including time.
-- Under READ COMMITTED, a second statement observes a concurrent winning
-- insert after ON CONFLICT waits for its transaction. No UPDATE/UPSERT.
create function public.artales_store_qr_communication_document(
 p_queue_id uuid,p_order_id uuid,p_recipient_user_id uuid,p_source_sha256 text,
 p_document_format text,p_content_utf8_hex text,p_document_sha256 text)
 returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare q artales_legal_private.qr_communication_queue%rowtype;
 d artales_legal_private.qr_communication_documents%rowtype; content_bytes bytea;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Communication document persistence requires READ COMMITTED' using errcode='25000'; end if;
 select * into q from artales_legal_private.qr_communication_queue where id=p_queue_id;
 if not found or p_order_id is distinct from q.order_id or p_recipient_user_id is distinct from q.recipient_user_id
 or p_source_sha256 is distinct from q.source_sha256 or p_document_format is distinct from q.document_format
 then return jsonb_build_object('ok',false,'code','source_mismatch'); end if;
 if p_content_utf8_hex is null or length(p_content_utf8_hex) not between 2 and 8388608
 or length(p_content_utf8_hex)%2<>0 or p_content_utf8_hex !~ '^[0-9a-f]+$'
 or p_document_sha256 is null or p_document_sha256 !~ '^[a-f0-9]{64}$'
 then return jsonb_build_object('ok',false,'code','invalid_document'); end if;
 content_bytes:=decode(p_content_utf8_hex,'hex');
 if encode(sha256(content_bytes),'hex') is distinct from p_document_sha256
 then return jsonb_build_object('ok',false,'code','invalid_document'); end if;
 begin
   perform convert_from(content_bytes,'UTF8');
 exception when character_not_in_repertoire or untranslatable_character then
   return jsonb_build_object('ok',false,'code','invalid_document');
 end;
 insert into artales_legal_private.qr_communication_documents(queue_id,source_sha256,document_format,content_utf8)
 values(q.id,q.source_sha256,q.document_format,content_bytes)
 on conflict(queue_id) do nothing;
 select * into strict d from artales_legal_private.qr_communication_documents where queue_id=q.id;
 if d.source_sha256 is distinct from q.source_sha256 or d.document_format is distinct from q.document_format
 or d.content_utf8 is distinct from content_bytes or d.document_sha256 is distinct from p_document_sha256
 then return jsonb_build_object('ok',false,'code','document_conflict'); end if;
 return jsonb_build_object('ok',true,'code','document_materialized','queue_id',q.id,'order_id',q.order_id,
   'source_sha256',d.source_sha256,'document_format',d.document_format,
   'document_sha256',d.document_sha256,'materialized_at',d.materialized_at);
end $$;

-- Existing owner boundary: application derives p_user_id from verified
-- active profile. No document reconstruction, mailbox/read/send inference.
-- A historical order with no queue must never acquire invented evidence.
create function public.artales_read_own_qr_communication_document(p_user_id uuid,p_order_id uuid,p_kind text)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare q artales_legal_private.qr_communication_queue%rowtype;
 d artales_legal_private.qr_communication_documents%rowtype;
begin
 if p_kind is null or p_kind not in ('seller_acceptance','verified_payment')
 or not exists(select 1 from public.profiles p join public.orders o on o.user_id=p.id
   where p.id=p_user_id and p.is_active and o.id=p_order_id and o.provider='manual_qr')
 then return jsonb_build_object('ok',false,'code','order_not_found'); end if;
 select * into q from artales_legal_private.qr_communication_queue
 where order_id=p_order_id and kind=p_kind and recipient_user_id=p_user_id;
 if not found then return jsonb_build_object('ok',false,'code','communication_source_unavailable'); end if;
 select * into d from artales_legal_private.qr_communication_documents where queue_id=q.id;
 if not found then return jsonb_build_object('ok',false,'code','document_queued'); end if;
 return jsonb_build_object('ok',true,'code','document_materialized','queue_id',q.id,'order_id',q.order_id,
   'kind',q.kind,'locale',q.locale,'source_sha256',d.source_sha256,'document_format',d.document_format,
   'document_sha256',d.document_sha256,'content_utf8_hex',encode(d.content_utf8,'hex'),
   'materialized_at',d.materialized_at,'content_type','text/plain; charset=utf-8');
end $$;
revoke execute on function public.artales_read_qr_communication_source(uuid),
 public.artales_store_qr_communication_document(uuid,uuid,uuid,text,text,text,text),
 public.artales_read_own_qr_communication_document(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_qr_communication_source(uuid),
 public.artales_store_qr_communication_document(uuid,uuid,uuid,text,text,text,text),
 public.artales_read_own_qr_communication_document(uuid,uuid,text) to service_role;
