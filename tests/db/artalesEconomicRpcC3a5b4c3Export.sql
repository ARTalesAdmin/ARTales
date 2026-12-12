-- Disposable CI only. Export the four pending synthetic C3a.5b.4.2c.2
-- fixtures through the real discovery/source/authority RPCs.
set role service_role;
set timezone='UTC';
with p as (
 select public.artales_list_pending_qr_communication_documents(20,null,null) as page
)
select jsonb_build_object('page',p.page,'evidence',(
 select jsonb_agg(jsonb_build_object(
   'queue_id',q.id,
   'source',public.artales_read_qr_communication_source(q.id),
   'authority',case q.kind
     when 'seller_acceptance' then public.artales_read_own_qr_seller_acceptance(q.recipient_user_id,q.order_id)
     when 'verified_payment' then public.artales_read_own_qr_payment_receipt(q.recipient_user_id,q.order_id) end,
   'before',public.artales_read_own_qr_communication_document(q.recipient_user_id,q.order_id,q.kind))
   order by e.n)
 from jsonb_array_elements(p.page->'items') with ordinality e(item,n)
 join artales_legal_private.qr_communication_queue q on q.id=(e.item->>'queue_id')::uuid
)) from p;
reset role;
