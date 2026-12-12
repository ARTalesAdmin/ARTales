-- Prior storage/concurrency tests have materialized all four earlier events.
do $$
begin
 if has_function_privilege('anon','public.artales_list_pending_qr_communication_documents(integer,timestamptz,uuid)','execute')
 or has_function_privilege('authenticated','public.artales_list_pending_qr_communication_documents(integer,timestamptz,uuid)','execute')
 or not has_function_privilege('service_role','public.artales_list_pending_qr_communication_documents(integer,timestamptz,uuid)','execute')
 then raise exception 'Pending discovery ACL mismatch'; end if;
end $$;
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; r jsonb; l text; offer jsonb;
begin
 if public.artales_list_pending_qr_communication_documents(20,null,null)
   is distinct from '{"ok":true,"has_more":false,"items":[]}'::jsonb
 or public.artales_list_pending_qr_communication_documents(0,null,null)->>'code' is distinct from 'invalid_request'
 or public.artales_list_pending_qr_communication_documents(51,null,null)->>'code' is distinct from 'invalid_request'
 or public.artales_list_pending_qr_communication_documents(null,null,null)->>'code' is distinct from 'invalid_request'
 or public.artales_list_pending_qr_communication_documents(1,clock_timestamp(),null)->>'code' is distinct from 'invalid_request'
 or public.artales_list_pending_qr_communication_documents(1,'infinity','00000000-0000-0000-0000-000000000000')->>'code' is distinct from 'invalid_request'
 then raise exception 'Invalid discovery limit/cursor or historical work'; end if;
 foreach l in array array['cs','en'] loop
   offer:=jsonb_build_object('kind',case l when 'cs' then 'credit_topup' else 'support' end,
     'package_code',case l when 'cs' then 'credit_5' else 'support_5' end,
     'country','DE','rail','sepa_qr','currency','EUR','amount_cents',500,'base_eur_cents',500,
     'credit_amount',case when l='cs' then 5 else null end,
     'title',case l when 'cs' then 'Zkušební dobití · 5 AT' else 'Synthetic support' end);
   r:=public.artales_prepare_qr_contract_review(u,'legal-batch-'||l,l,offer);
   if r->>'code' is distinct from 'review_prepared' then raise exception 'Batch fixture review failed: %',r; end if;
 end loop;
end $$;
do $$
declare q artales_legal_private.qr_reviews%rowtype; r jsonb; oid uuid;
 admin uuid:='c1000000-0000-4000-8000-000000000001';
begin
 for q in select * from artales_legal_private.qr_reviews where request_key in ('legal-batch-cs','legal-batch-en') loop
   r:=public.artales_confirm_qr_contract_review(q.user_id,q.id,q.review_digest,q.offer,true,true);
   if r->>'code' is distinct from 'order_confirmed' then raise exception 'Batch fixture confirmation failed: %',r; end if;
   oid:=(r->>'order_id')::uuid;
   r:=public.artales_fulfill_verified_payment(oid,'manual_qr','ci-'||q.request_key,500,'EUR',admin);
   if r->>'code' is distinct from 'fulfilled' then raise exception 'Batch fixture payment failed: %',r; end if;
 end loop;
end $$;
do $$
declare all_rows jsonb; first_page jsonb; second_page jsonb; tail_page jsonb; cursor_row jsonb; q record;
 expected jsonb;
begin
 all_rows:=public.artales_list_pending_qr_communication_documents(50,null,null);
 if all_rows->>'ok' is distinct from 'true' or all_rows->>'has_more' is distinct from 'false'
 or jsonb_array_length(all_rows->'items')<>4
 then raise exception 'Incorrect pending work cardinality'; end if;
 select jsonb_agg(jsonb_build_object('queue_id',s.id,'order_id',s.order_id,'recipient_user_id',s.recipient_user_id,
   'queued_at',to_char(s.queued_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"')) order by s.queued_at,s.id)
 into expected from artales_legal_private.qr_communication_queue s
 where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id);
 if all_rows->'items' is distinct from expected then raise exception 'Discovery order or identity mismatch'; end if;
 first_page:=public.artales_list_pending_qr_communication_documents(2,null,null);
 cursor_row:=first_page->'items'->1;
 second_page:=public.artales_list_pending_qr_communication_documents(2,(cursor_row->>'queued_at')::timestamptz,(cursor_row->>'queue_id')::uuid);
 if first_page->>'has_more' is distinct from 'true' or second_page->>'has_more' is distinct from 'false'
 or jsonb_array_length(first_page->'items')<>2 or jsonb_array_length(second_page->'items')<>2
 or ((first_page->'items')||(second_page->'items')) is distinct from (all_rows->'items')
 then raise exception 'Keyset paging skipped or duplicated work: first %, second %, expected %',first_page,second_page,all_rows; end if;
 cursor_row:=second_page->'items'->1;
 tail_page:=public.artales_list_pending_qr_communication_documents(2,(cursor_row->>'queued_at')::timestamptz,(cursor_row->>'queue_id')::uuid);
 if tail_page is distinct from '{"ok":true,"has_more":false,"items":[]}'::jsonb then raise exception 'Invalid end cursor'; end if;
 for q in select value as item from jsonb_array_elements(all_rows->'items') loop
   if q.item ?| array['source_utf8_hex','content_utf8_hex','email','delivered_at']
   then raise exception 'Discovery exposed document content or communication claim'; end if;
 end loop;
 raise notice 'PASS: bounded pending discovery, exact UTC keyset, no historical or materialized work';
end $$;
reset role;
-- Prove a newly stored document leaves discovery without permanently replacing
-- its real render fixture with synthetic text.
begin;
set local role service_role;
do $$
declare q artales_legal_private.qr_communication_queue%rowtype; b bytea:=convert_to('CI temporary storage probe','UTF8'); r jsonb;
begin
 select s.* into strict q from artales_legal_private.qr_communication_queue s
 where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id)
 order by s.queued_at,s.id limit 1;
 r:=public.artales_store_qr_communication_document(q.id,q.order_id,q.recipient_user_id,q.source_sha256,q.document_format,encode(b,'hex'),encode(sha256(b),'hex'));
 if r->>'code' is distinct from 'document_materialized'
 or jsonb_array_length(public.artales_list_pending_qr_communication_documents(50,null,null)->'items')<>3
 or exists(select 1 from jsonb_array_elements(public.artales_list_pending_qr_communication_documents(50,null,null)->'items') x where x->>'queue_id'=q.id::text)
 then raise exception 'Materialized document remains pending'; end if;
end $$;
rollback;
