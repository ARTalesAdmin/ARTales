-- Read-only order scoped discovery over actual synthetic pending fixtures.
do $$
begin
 if has_function_privilege('anon','public.artales_list_pending_qr_documents_for_order(uuid,uuid)','execute')
 or has_function_privilege('authenticated','public.artales_list_pending_qr_documents_for_order(uuid,uuid)','execute')
 or not has_function_privilege('service_role','public.artales_list_pending_qr_documents_for_order(uuid,uuid)','execute')
 then raise exception 'Order discovery ACL mismatch'; end if;
end $$;
set role service_role;
do $$
declare q record; owner_page jsonb; admin_page jsonb; expected jsonb; stored_order uuid;
 admin uuid:='c1000000-0000-4000-8000-000000000001';
 other_account uuid:='c4100000-0000-4000-8000-000000000001';
 inactive_account uuid:='c4100000-0000-4000-8000-000000000004';
begin
 for q in select distinct s.order_id,s.recipient_user_id
 from artales_legal_private.qr_communication_queue s
 where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id)
 loop
   owner_page:=public.artales_list_pending_qr_documents_for_order(q.recipient_user_id,q.order_id);
   admin_page:=public.artales_list_pending_qr_documents_for_order(admin,q.order_id);
   select jsonb_agg(j.value order by j.n) into expected
   from jsonb_array_elements(public.artales_list_pending_qr_communication_documents(20,null,null)->'items') with ordinality j(value,n)
   where j.value->>'order_id'=q.order_id::text;
   if owner_page is distinct from admin_page
    or owner_page is distinct from jsonb_build_object('ok',true,'has_more',false,'items',expected)
    or jsonb_array_length(owner_page->'items')<>2
    or public.artales_list_pending_qr_documents_for_order(other_account,q.order_id)
      is distinct from '{"ok":false,"code":"order_not_found"}'::jsonb
    or public.artales_list_pending_qr_documents_for_order(inactive_account,q.order_id)
      is distinct from '{"ok":false,"code":"order_not_found"}'::jsonb
    or public.artales_list_pending_qr_documents_for_order(null,q.order_id)
      is distinct from '{"ok":false,"code":"order_not_found"}'::jsonb
   then raise exception 'Order discovery scope mismatch'; end if;
 end loop;
 select s.order_id into strict stored_order from artales_legal_private.qr_communication_queue s
 where exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=s.id)
 order by s.queued_at,s.id limit 1;
 if public.artales_list_pending_qr_documents_for_order(admin,stored_order)
    is distinct from '{"ok":true,"has_more":false,"items":[]}'::jsonb
 or public.artales_list_pending_qr_documents_for_order(admin,null)
    is distinct from '{"ok":false,"code":"order_not_found"}'::jsonb
 then raise exception 'Stored or absent order discovery mismatch'; end if;
 raise notice 'PASS: owner/admin order-only discovery, no cross-account or stored work';
end $$;
reset role;
