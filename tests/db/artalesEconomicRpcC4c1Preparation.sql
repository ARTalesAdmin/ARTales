-- Before actual renderer integration: no previous storage fixture backfill.
do $$
begin
 if exists(select 1 from artales_legal_private.qr_communication_email_jobs)
 or has_table_privilege('anon','artales_legal_private.qr_communication_email_jobs','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('authenticated','artales_legal_private.qr_communication_email_jobs','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('service_role','artales_legal_private.qr_communication_email_jobs','INSERT,UPDATE,DELETE,TRUNCATE')
 or has_any_column_privilege('service_role','artales_legal_private.qr_communication_email_jobs','INSERT')
 or not has_table_privilege('service_role','artales_legal_private.qr_communication_email_jobs','SELECT')
 or has_function_privilege('service_role','artales_legal_private.enqueue_qr_document_email()','execute')
 or has_function_privilege('authenticated','artales_legal_private.enqueue_qr_document_email()','execute')
 or has_function_privilege('anon','public.artales_read_qr_document_email_job(uuid)','execute')
 or has_function_privilege('authenticated','public.artales_read_qr_document_email_job(uuid)','execute')
 or not has_function_privilege('service_role','public.artales_read_qr_document_email_job(uuid)','execute')
 then raise exception 'Email job ACL or historical backfill mismatch'; end if;
end $$;
create function public.ci_fail_qr_email_job() returns trigger language plpgsql as $$
begin raise exception 'CI email job append failure' using errcode='23514'; end $$;
create trigger ci_fail_qr_email_job before insert on artales_legal_private.qr_communication_email_jobs
 for each row execute function public.ci_fail_qr_email_job();
set role service_role;
do $$
declare q artales_legal_private.qr_communication_queue%rowtype;
 b bytea:=convert_to('CI atomic email intent probe','UTF8'); old_count bigint;
begin
 select s.* into strict q from artales_legal_private.qr_communication_queue s
 where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id)
 order by s.queued_at,s.id limit 1;
 select count(*) into old_count from public.artales_inbox_messages;
 if public.artales_read_qr_document_email_job(q.id) is not null then raise exception 'Premature email job'; end if;
 begin
   perform public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,
    q.document_format,encode(b,'hex'),encode(sha256(b),'hex'));
   raise exception 'Expected email intent failure';
 exception when check_violation then
   if sqlerrm<>'CI email job append failure' then raise; end if;
 end;
 if public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind)->>'code' is distinct from 'document_queued'
 or exists(select 1 from artales_legal_private.qr_communication_email_jobs)
 or exists(select 1 from artales_legal_private.qr_communication_documents where queue_id=q.id)
 or (select count(*) from public.artales_inbox_messages)<>old_count
 then raise exception 'Email intent failure left partial document or notice'; end if;
end $$;
reset role;
drop trigger ci_fail_qr_email_job on artales_legal_private.qr_communication_email_jobs;
drop function public.ci_fail_qr_email_job();
