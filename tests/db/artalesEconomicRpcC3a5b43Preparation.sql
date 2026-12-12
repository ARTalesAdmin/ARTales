-- Run after synthetic storage tests, before actual renderer integration.
do $$
begin
 if exists(select 1 from public.artales_inbox_messages where qr_order_id is not null or delivery_key like 'qr-document:v1:%')
 or has_table_privilege('authenticated','public.artales_inbox_messages','INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('anon','public.artales_inbox_messages','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_function_privilege('anon','public.artales_read_inbox(timestamptz,uuid,integer)','execute')
 or not has_function_privilege('authenticated','public.artales_read_inbox(timestamptz,uuid,integer)','execute')
 or has_function_privilege('service_role','public.artales_read_inbox(timestamptz,uuid,integer)','execute')
 or has_function_privilege('authenticated','artales_legal_private.notify_qr_document_available()','execute')
 or has_function_privilege('service_role','artales_legal_private.notify_qr_document_available()','execute')
 then raise exception 'Inbox document ACL or backfill mismatch'; end if;
end $$;
create function public.ci_fail_qr_document_notice() returns trigger language plpgsql as $$
begin
 if new.delivery_key like 'qr-document:v1:%' then
   raise exception 'CI document notice failure' using errcode='23514';
 end if;
 return new;
end $$;
create trigger ci_fail_qr_document_notice before insert on public.artales_inbox_messages
 for each row execute function public.ci_fail_qr_document_notice();
set role service_role;
do $$
declare q artales_legal_private.qr_communication_queue%rowtype;
 b bytea:=convert_to('CI atomic notice probe','UTF8'); old_count bigint;
begin
 select s.* into strict q from artales_legal_private.qr_communication_queue s
 where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id)
 order by s.queued_at,s.id limit 1;
 select count(*) into old_count from public.artales_inbox_messages;
 -- Direct notices for a pending event cannot be created before storage.
 begin
   insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,
    subject_cs,subject_en,body_cs,body_en,qr_order_id)
   values(q.recipient_user_id,'qr-document:v1:'||q.id,'transaction',1,'Test','Test','Test','Test',q.order_id);
   raise exception 'Pending document notice accepted';
 exception when check_violation then
   -- The artificial failure trigger runs after the canonical guard
   -- alphabetically; verify the guard separately after dropping it below.
   if sqlerrm not in ('CI document notice failure','QR document notice requires matching stored copy') then raise; end if;
 end;
 begin
   perform public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,
    q.document_format,encode(b,'hex'),encode(sha256(b),'hex'));
   raise exception 'Expected Inbox failure';
 exception when check_violation then
   if sqlerrm<>'CI document notice failure' then raise; end if;
 end;
 if public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind)->>'code' is distinct from 'document_queued'
 or exists(select 1 from artales_legal_private.qr_communication_documents where queue_id=q.id)
 or (select count(*) from public.artales_inbox_messages)<>old_count
 or jsonb_array_length(public.artales_list_pending_qr_communication_documents(20,null,null)->'items')<>4
 then raise exception 'Failed Inbox notice left partial document or queue change'; end if;
end $$;
reset role;
drop trigger ci_fail_qr_document_notice on public.artales_inbox_messages;
drop function public.ci_fail_qr_document_notice();
set role service_role;
do $$
declare q artales_legal_private.qr_communication_queue%rowtype;
begin
 select s.* into strict q from artales_legal_private.qr_communication_queue s
 where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id)
 order by s.queued_at,s.id limit 1;
 begin
   insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,
    subject_cs,subject_en,body_cs,body_en,qr_order_id)
   values(q.recipient_user_id,'qr-document:v1:'||q.id,'transaction',1,'Test','Test','Test','Test',q.order_id);
   raise exception 'Pending document notice accepted';
 exception when check_violation then
   if sqlerrm<>'QR document notice requires matching stored copy' then raise; end if;
 end;
 raise notice 'PASS: no fabricated pending notice; failed Inbox append rolls document back';
end $$;
reset role;
