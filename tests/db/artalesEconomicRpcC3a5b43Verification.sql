-- After actual renderer/store integration, four new documents and notices,
-- no backfill of earlier synthetic storage-test documents.
do $$
begin
 if (select count(*) from public.artales_inbox_messages where qr_order_id is not null)<>4
 or exists(
   select 1 from public.artales_inbox_messages m
   left join artales_legal_private.qr_communication_queue q on m.delivery_key='qr-document:v1:'||q.id
   left join artales_legal_private.qr_communication_documents d on d.queue_id=q.id
   where m.qr_order_id is not null and
    (d.queue_id is null or m.user_id is distinct from q.recipient_user_id
      or m.qr_order_id is distinct from q.order_id or m.created_at is distinct from d.materialized_at
      or m.available_at is distinct from d.materialized_at or m.category<>'transaction'
      or m.action_required or m.destination is not null or m.template_version<>1
      or m.subject_en is distinct from case q.kind when 'seller_acceptance' then 'Order acceptance confirmation' else 'Verified payment confirmation' end)
 )
 or exists(select 1 from public.artales_inbox_messages m join public.artales_inbox_read_receipts r on r.message_id=m.id
   where m.qr_order_id is not null)
 then raise exception 'Stored document Inbox cardinality, identity or premature receipt mismatch'; end if;
end $$;
-- Test account RLS and existing Inbox read contract with actual generated notices.
set role authenticated;
select set_config('request.jwt.claim.sub','c1000000-0000-4000-8000-000000000002',false);
do $$
declare m uuid; a jsonb; p jsonb; n bigint;
begin
 select count(*) into n from public.artales_inbox_messages where qr_order_id is not null;
 p:=public.artales_read_inbox(null,null,50);
 if n<>4 or (select count(*) from jsonb_array_elements(p->'messages') j
   where j->>'qr_order_id' is not null and j->>'category'='transaction')<>4
 then raise exception 'Owner Inbox document links missing'; end if;
 select id into m from public.artales_inbox_messages where qr_order_id is not null order by created_at desc,id desc limit 1;
 n:=(public.artales_inbox_summary()->>'unread')::bigint;
 a:=public.artales_mark_inbox_read(m);
 if a->>'ok' is distinct from 'true'
 or public.artales_mark_inbox_read(m) is distinct from a
 or (public.artales_inbox_summary()->>'unread')::bigint<>n-1
 then raise exception 'Document Inbox read replay or count mismatch'; end if;
end $$;
select set_config('request.jwt.claim.sub','c4100000-0000-4000-8000-000000000001',false);
do $$
begin
 if exists(select 1 from public.artales_inbox_messages where qr_order_id is not null)
 or exists(select 1 from jsonb_array_elements(public.artales_read_inbox(null,null,50)->'messages') j where j->>'qr_order_id' is not null)
 then raise exception 'Cross-account document link exposure'; end if;
end $$;
reset role;
do $$
begin
 if (select count(*) from public.artales_inbox_messages where qr_order_id is not null)<>4
 or (select count(*) from public.artales_inbox_read_receipts r join public.artales_inbox_messages m on m.id=r.message_id where m.qr_order_id is not null)<>1
 or (select count(*) from artales_legal_private.qr_communication_documents)<>8
 then raise exception 'Read receipt changed document or notice history'; end if;
 raise notice 'PASS: real rendered document notices exactly once, safe owned links, unread and read replay';
end $$;
