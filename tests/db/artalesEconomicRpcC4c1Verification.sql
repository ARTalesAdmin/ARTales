-- After actual renderer/store integration: four real job sources and no
-- retroactive jobs for earlier synthetic storage-test documents.
set role service_role;
do $$
declare j artales_legal_private.qr_communication_email_jobs%rowtype;
 q artales_legal_private.qr_communication_queue%rowtype; a jsonb; original jsonb; historical uuid;
begin
 if (select count(*) from artales_legal_private.qr_communication_email_jobs)<>4
 or exists(select 1 from artales_legal_private.qr_communication_email_jobs job_row
   left join public.artales_inbox_messages m on m.delivery_key='qr-document:v1:'||job_row.queue_id
   where m.id is null or m.user_id is distinct from job_row.recipient_user_id)
 then raise exception 'Email job cardinality or Inbox linkage mismatch'; end if;
 for j in select * from artales_legal_private.qr_communication_email_jobs loop
   select * into strict q from artales_legal_private.qr_communication_queue where id=j.queue_id;
   a:=public.artales_read_qr_document_email_job(j.queue_id);
   original:=public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind);
   if a->>'code' is distinct from 'email_job_awaiting_recipient'
   or a->>'queue_id' is distinct from j.queue_id::text
   or a->>'recipient_user_id' is distinct from q.recipient_user_id::text
   or a->>'order_id' is distinct from q.order_id::text
   or a->>'template_version' is distinct from 'artales-qr-document-email-v1'
   or a->'document' is distinct from original
   or j.document_sha256 is distinct from original->>'document_sha256'
   or j.queued_at is distinct from (original->>'materialized_at')::timestamptz
   or a ?| array['email','to','sent_at','dispatched_at','delivered_at','provider_message_id']
   then raise exception 'Email intent projection mismatch'; end if;
 end loop;
 select d.queue_id into strict historical from artales_legal_private.qr_communication_documents d
 where not exists(select 1 from artales_legal_private.qr_communication_email_jobs prior_job where prior_job.queue_id=d.queue_id)
 order by d.materialized_at,d.queue_id limit 1;
 if public.artales_read_qr_document_email_job(historical) is not null
 or public.artales_read_qr_document_email_job(null) is not null
 then raise exception 'Historical or absent email job fabricated'; end if;
 raise notice 'PASS: four source-bound email intents, exact stored attachment, no recipient address or delivery assertion';
end $$;
reset role;
do $$
begin
 begin
   update artales_legal_private.qr_communication_email_jobs set queued_at=clock_timestamp();
   raise exception 'Expected immutable email job';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
end $$;
