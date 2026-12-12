-- C3a.5b.4.4 isolated PG17 candidate: post-commit order-scoped discovery.
-- No migration, payment mutation, scheduler or external send.
-- Trusted server passes verified actor identity, never request JSON.
create function public.artales_list_pending_qr_documents_for_order(p_actor_id uuid,p_order_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare owner_id uuid; result jsonb;
begin
 select o.user_id into owner_id from public.orders o
 join public.profiles a on a.id=p_actor_id and a.is_active
   and (a.id=o.user_id or a.role::text='admin')
 where o.id=p_order_id and o.provider='manual_qr';
 if not found or owner_id is null then
   return jsonb_build_object('ok',false,'code','order_not_found');
 end if;
 select jsonb_build_object('ok',true,'has_more',false,
   'items',coalesce(jsonb_agg(jsonb_build_object('queue_id',q.id,'order_id',q.order_id,
     'recipient_user_id',q.recipient_user_id,
     'queued_at',to_char(q.queued_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'))
     order by q.queued_at,q.id),'[]'::jsonb))
 into result from artales_legal_private.qr_communication_queue q
 where q.order_id=p_order_id and q.recipient_user_id=owner_id
   and not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=q.id);
 -- One seller acceptance and one verified payment per order, enforced by
 -- the existing queue UNIQUE(order_id,kind). Fail closed if contract drifts.
 if jsonb_array_length(result->'items')>2 then
   raise exception 'Unexpected order document cardinality' using errcode='23514';
 end if;
 return result;
end $$;
revoke execute on function public.artales_list_pending_qr_documents_for_order(uuid,uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.artales_list_pending_qr_documents_for_order(uuid,uuid) to service_role;
