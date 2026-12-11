-- Synthetic database storage tests; not a claim that SQL renders a customer TXT.
-- The Node exact-render tests run separately; later integration joins these.
do $$
declare f regprocedure;
begin
 if exists(select 1 from artales_legal_private.qr_communication_documents)
 or has_table_privilege('anon','artales_legal_private.qr_communication_documents','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('authenticated','artales_legal_private.qr_communication_documents','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_any_column_privilege('authenticated','artales_legal_private.qr_communication_documents','INSERT')
 or has_table_privilege('service_role','artales_legal_private.qr_communication_documents','INSERT,UPDATE,DELETE,TRUNCATE')
 or not has_column_privilege('service_role','artales_legal_private.qr_communication_documents','content_utf8','INSERT')
 or has_column_privilege('service_role','artales_legal_private.qr_communication_documents','materialized_at','INSERT')
 or has_column_privilege('service_role','artales_legal_private.qr_communication_documents','document_sha256','INSERT')
 or has_function_privilege('service_role','artales_legal_private.guard_qr_communication_document()','execute')
 then raise exception 'Document store ACL or no-backfill mismatch'; end if;
 foreach f in array array['public.artales_read_qr_communication_source(uuid)'::regprocedure,
 'public.artales_store_qr_communication_document(uuid,uuid,uuid,text,text,text,text)'::regprocedure,
 'public.artales_read_own_qr_communication_document(uuid,uuid,text)'::regprocedure] loop
   if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
     or not has_function_privilege('service_role',f,'execute')
   then raise exception 'Document RPC ACL mismatch: %',f; end if;
 end loop;
end $$;
set role service_role;
do $$
declare q artales_legal_private.qr_communication_queue%rowtype; src jsonb; old_order uuid;
 u uuid:='c1000000-0000-4000-8000-000000000002';other uuid:='c1000000-0000-4000-8000-000000000003';
begin
 for q in select * from artales_legal_private.qr_communication_queue loop
   src:=public.artales_read_qr_communication_source(q.id);
   if src is distinct from jsonb_build_object('id',q.id,'order_id',q.order_id,'recipient_user_id',q.recipient_user_id,
     'kind',q.kind,'acceptance_id',q.acceptance_id,'receipt_id',q.receipt_id,'locale',q.locale,
     'source_format',q.source_format,'document_format',q.document_format,
     'source_utf8_hex',encode(q.source_utf8,'hex'),'source_sha256',q.source_sha256,'queued_at',q.queued_at)
   or public.artales_read_own_qr_communication_document(u,q.order_id,q.kind)->>'code' is distinct from 'document_queued'
   or public.artales_read_own_qr_communication_document(other,q.order_id,q.kind)->>'code' is distinct from 'order_not_found'
   or public.artales_read_own_qr_communication_document(u,q.order_id,'arbitrary')->>'code' is distinct from 'order_not_found'
   then raise exception 'Source envelope, queue or owner boundary mismatch'; end if;
 end loop;
 select c.order_id into strict old_order from artales_legal_private.qr_confirmations c
 join artales_legal_private.qr_reviews r on r.id=c.review_id where r.request_key='legal-seller-cs';
 if public.artales_read_own_qr_communication_document(u,old_order,'seller_acceptance')->>'code'
   is distinct from 'communication_source_unavailable'
 or public.artales_read_qr_communication_source('00000000-0000-0000-0000-000000000000') is not null
 then raise exception 'Historical or missing source fabricated'; end if;
end $$;
reset role;

create function public.ci_fail_qr_document_store() returns trigger language plpgsql as $$
begin
 if current_setting('artales.ci.fail_document',true)='yes'
 then raise exception 'CI document store failure' using errcode='23514'; end if;
 return new;
end $$;
create trigger ci_fail_qr_document_store after insert on artales_legal_private.qr_communication_documents
 for each row execute function public.ci_fail_qr_document_store();
set role service_role;
do $$
declare q artales_legal_private.qr_communication_queue%rowtype;
 content bytea; alt bytea; h text; hex text; stored jsonb; readback jsonb;
 other uuid:='c1000000-0000-4000-8000-000000000003';
begin
 for q in select * from artales_legal_private.qr_communication_queue where locale='cs' order by kind loop
   content:=convert_to('Syntetický test uložení – '||q.kind||E'\n','UTF8');
   alt:=content||convert_to('different','UTF8');
   h:=encode(sha256(content),'hex');hex:=encode(content,'hex');
   if public.artales_store_qr_communication_document(q.id,q.order_id,other,q.source_sha256,q.document_format,hex,h)->>'code' is distinct from 'source_mismatch'
   or public.artales_store_qr_communication_document(q.id,other,q.recipient_user_id,q.source_sha256,q.document_format,hex,h)->>'code' is distinct from 'source_mismatch'
   or public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,repeat('0',64),q.document_format,hex,h)->>'code' is distinct from 'source_mismatch'
   or public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,'future',hex,h)->>'code' is distinct from 'source_mismatch'
   or public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,hex,repeat('0',64))->>'code' is distinct from 'invalid_document'
   or public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,'a',h)->>'code' is distinct from 'invalid_document'
   or public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,'ff',encode(sha256(decode('ff','hex')),'hex'))->>'code' is distinct from 'invalid_document'
   then raise exception 'Invalid document accepted'; end if;
   begin
     insert into artales_legal_private.qr_communication_documents(queue_id,source_sha256,document_format,content_utf8)
       values(q.id,repeat('0',64),q.document_format,content);
     raise exception 'Expected direct source mismatch denial';
   exception when check_violation then if sqlerrm<>'Communication document source mismatch' then raise; end if;
   end;
   perform set_config('artales.ci.fail_document','yes',true);
   begin
     perform public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,hex,h);
     raise exception 'Expected document write rollback';
   exception when check_violation then if sqlerrm<>'CI document store failure' then raise; end if; end;
   if public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind)->>'code' is distinct from 'document_queued'
    or not exists(select 1 from artales_legal_private.qr_communication_queue where id=q.id and source_sha256=q.source_sha256)
    or exists(select 1 from artales_legal_private.qr_communication_documents where queue_id=q.id)
   then raise exception 'Failed materialization changed source or left partial document'; end if;
   perform set_config('artales.ci.fail_document','no',true);
   stored:=public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,hex,h);
   readback:=public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind);
   if stored->>'code' is distinct from 'document_materialized'
    or stored->>'document_sha256' is distinct from h
    or stored->>'source_sha256' is distinct from q.source_sha256
    or stored->>'queue_id' is distinct from q.id::text
    or readback->>'code' is distinct from 'document_materialized'
    or readback->>'content_utf8_hex' is distinct from hex
    or readback->>'document_sha256' is distinct from h
    or readback->>'materialized_at' is distinct from stored->>'materialized_at'
    or (stored->>'materialized_at')::timestamptz<q.queued_at
    or readback->>'content_type' is distinct from 'text/plain; charset=utf-8'
    or readback ?| array['recipient_user_id','delivered_at','dispatched_at','available_at','contract_concluded_at']
    or public.artales_read_own_qr_communication_document(other,q.order_id,q.kind)->>'code' is distinct from 'order_not_found'
   then raise exception 'Stored document bytes or identity mismatch'; end if;
   if public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,hex,h) is distinct from stored
   or public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,
       encode(alt,'hex'),encode(sha256(alt),'hex'))->>'code' is distinct from 'document_conflict'
   or public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind) is distinct from readback
   then raise exception 'Replay or conflict changed first copy'; end if;
 end loop;
 raise notice 'PASS: source-bound exact stored UTF-8, rollback, replay, conflicts and owner-only read';
end $$;
reset role;
drop trigger ci_fail_qr_document_store on artales_legal_private.qr_communication_documents;
drop function public.ci_fail_qr_document_store();
do $$
begin
 if (select count(*) from artales_legal_private.qr_communication_documents)<>2
 or (select count(*) from artales_legal_private.qr_communication_queue)<>4
 then raise exception 'Unexpected materialization cardinality'; end if;
 begin
   update artales_legal_private.qr_communication_documents set materialized_at=clock_timestamp();
   raise exception 'Expected immutable document denial';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
end $$;
