-- C4c.1 isolated PG17 candidate: transactional intent to communicate an
-- already stored QR document by email. This is NOT a send or delivery.
-- No raw email address, provider, credentials, historical backfill or migration.
create table artales_legal_private.qr_communication_email_jobs (
 queue_id uuid primary key references artales_legal_private.qr_communication_documents(queue_id) on delete restrict,
 recipient_user_id uuid not null,
 document_sha256 text not null check(document_sha256 ~ '^[a-f0-9]{64}$'),
 template_version text not null check(template_version='artales-qr-document-email-v1'),
 queued_at timestamptz not null check(isfinite(queued_at))
);
alter table artales_legal_private.qr_communication_email_jobs enable row level security;
revoke all on artales_legal_private.qr_communication_email_jobs from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_communication_email_jobs to service_role;
create trigger artales_no_qr_email_job_rewrite before update or delete on artales_legal_private.qr_communication_email_jobs
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_qr_email_job_truncate before truncate on artales_legal_private.qr_communication_email_jobs
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Private fixed-purpose trigger follows the existing queue writer pattern.
-- No client or service INSERT grant, no externally callable definer RPC.
create function artales_legal_private.enqueue_qr_document_email() returns trigger
 language plpgsql security definer set search_path=pg_catalog as $$
declare q artales_legal_private.qr_communication_queue%rowtype;
begin
 if tg_op<>'INSERT' or tg_when<>'AFTER'
 or tg_relid<>'artales_legal_private.qr_communication_documents'::regclass
 then raise exception 'QR email job trigger mismatch' using errcode='23514'; end if;
 select * into strict q from artales_legal_private.qr_communication_queue where id=new.queue_id;
 if not exists(select 1 from public.orders o where o.id=q.order_id and o.user_id=q.recipient_user_id and o.provider='manual_qr')
 then raise exception 'QR email job recipient mismatch' using errcode='23514'; end if;
 insert into artales_legal_private.qr_communication_email_jobs(queue_id,recipient_user_id,document_sha256,template_version,queued_at)
 values(q.id,q.recipient_user_id,new.document_sha256,'artales-qr-document-email-v1',new.materialized_at);
 return new;
end $$;
revoke execute on function artales_legal_private.enqueue_qr_document_email() from public,anon,authenticated,service_role;
create trigger artales_enqueue_qr_document_email after insert on artales_legal_private.qr_communication_documents
 for each row execute function artales_legal_private.enqueue_qr_document_email();

-- Internal immutable job projection. A future recipient resolver must verify
-- the account's contact separately; no destination or delivery claim here.
create function public.artales_read_qr_document_email_job(p_queue_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select jsonb_build_object('ok',true,'code','email_job_awaiting_recipient',
   'queue_id',j.queue_id,'recipient_user_id',j.recipient_user_id,'order_id',q.order_id,
   'template_version',j.template_version,'queued_at',j.queued_at,
   'document',jsonb_build_object('ok',true,'code','document_materialized',
     'queue_id',q.id,'order_id',q.order_id,'kind',q.kind,'locale',q.locale,
     'source_sha256',d.source_sha256,'document_format',d.document_format,
     'document_sha256',d.document_sha256,'content_utf8_hex',encode(d.content_utf8,'hex'),
     'materialized_at',d.materialized_at,'content_type','text/plain; charset=utf-8'))
 from artales_legal_private.qr_communication_email_jobs j
 join artales_legal_private.qr_communication_documents d on d.queue_id=j.queue_id and d.document_sha256=j.document_sha256
 join artales_legal_private.qr_communication_queue q on q.id=j.queue_id and q.recipient_user_id=j.recipient_user_id
 where j.queue_id=p_queue_id and j.queued_at=d.materialized_at
$$;
revoke execute on function public.artales_read_qr_document_email_job(uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_qr_document_email_job(uuid) to service_role;
