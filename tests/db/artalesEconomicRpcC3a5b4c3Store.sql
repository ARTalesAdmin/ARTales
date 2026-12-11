-- Disposable CI only. Fixed SQL and typed data import, never evaluate
-- generated SQL. Execute the real immutable-store RPC on V1 renderer bytes.
set timezone='UTC';
begin;
create temp table ci_qr_render_input(payload jsonb not null);
\copy ci_qr_render_input(payload) from '.ci-qr-materialization/inputs.csv' with (format csv)
create temp table ci_qr_render_results(queue_id uuid primary key,result jsonb not null);
grant select on ci_qr_render_input to service_role;
grant select,insert on ci_qr_render_results to service_role;
set local role service_role;
do $$
declare i record; q artales_legal_private.qr_communication_queue%rowtype;
 a jsonb; replay jsonb; owned jsonb; other_account jsonb;
begin
 if (select count(*) from ci_qr_render_input)<>4
 or (select count(distinct payload->>'p_queue_id') from ci_qr_render_input)<>4
 then raise exception 'Expected four distinct renderer inputs'; end if;
 for i in
   select r.* from ci_qr_render_input x cross join lateral jsonb_to_record(x.payload) as r(
     p_queue_id uuid,p_order_id uuid,p_recipient_user_id uuid,p_source_sha256 text,
     p_document_format text,p_content_utf8_hex text,p_document_sha256 text)
 loop
   select * into strict q from artales_legal_private.qr_communication_queue where id=i.p_queue_id;
   if public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind)->>'code'
     is distinct from 'document_queued'
   then raise exception 'Expected pending renderer fixture'; end if;
   a:=public.artales_store_qr_communication_document(i.p_queue_id,i.p_order_id,i.p_recipient_user_id,
     i.p_source_sha256,i.p_document_format,i.p_content_utf8_hex,i.p_document_sha256);
   if a->>'code' is distinct from 'document_materialized' then raise exception 'Renderer storage rejected: %',a->>'code'; end if;
   replay:=public.artales_store_qr_communication_document(i.p_queue_id,i.p_order_id,i.p_recipient_user_id,
     i.p_source_sha256,i.p_document_format,i.p_content_utf8_hex,i.p_document_sha256);
   if replay is distinct from a then raise exception 'Actual renderer replay changed acknowledgement'; end if;
   owned:=public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind);
   other_account:=public.artales_read_own_qr_communication_document('c1000000-0000-4000-8000-000000000003',q.order_id,q.kind);
   if owned->>'code' is distinct from 'document_materialized'
     or owned->>'content_utf8_hex' is distinct from i.p_content_utf8_hex
     or owned->>'document_sha256' is distinct from i.p_document_sha256
     or other_account is distinct from '{"ok":false,"code":"order_not_found"}'::jsonb
   then raise exception 'Real renderer stored byte or owner boundary mismatch'; end if;
   insert into ci_qr_render_results values(q.id,jsonb_build_object('queue_id',q.id,'ack',a,'owned',owned,'other',other_account));
 end loop;
 if public.artales_list_pending_qr_communication_documents(20,null,null)
   is distinct from '{"ok":true,"has_more":false,"items":[]}'::jsonb
 then raise exception 'Actual renderer fixtures did not drain'; end if;
end $$;
commit;
-- Only emit real acknowledgement evidence after the database commit.
set role service_role;
select jsonb_build_object('results',(select jsonb_agg(result order by queue_id) from ci_qr_render_results),
 'pending',public.artales_list_pending_qr_communication_documents(20,null,null));
reset role;
