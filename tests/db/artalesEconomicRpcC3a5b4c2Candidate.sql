-- C3a.5b.4.2c.2 isolated PG17 candidate, not a migration.
-- Bounded read-only discovery, no claim, delivery, scheduler or economic write.
create index artales_qr_communication_scan_idx
 on artales_legal_private.qr_communication_queue(queued_at,id);

create function public.artales_list_pending_qr_communication_documents(
 p_limit integer,p_after_at timestamptz,p_after_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare result jsonb;
begin
 if p_limit is null or p_limit not between 1 and 50
 or (p_after_at is null)<>(p_after_id is null)
 or (p_after_at is not null and not isfinite(p_after_at))
 then return jsonb_build_object('ok',false,'code','invalid_request'); end if;
 with pending as (
   select q.id,q.order_id,q.recipient_user_id,q.queued_at
   from artales_legal_private.qr_communication_queue q
   where not exists(select 1 from artales_legal_private.qr_communication_documents d where d.queue_id=q.id)
     and (p_after_at is null or (q.queued_at,q.id)>(p_after_at,p_after_id))
   order by q.queued_at,q.id limit p_limit+1
 ), numbered as (
   select *,row_number() over(order by queued_at,id) as n from pending
 )
 select jsonb_build_object('ok',true,'has_more',count(*)>p_limit,
   'items',coalesce(jsonb_agg(jsonb_build_object('queue_id',id,'order_id',order_id,
     'recipient_user_id',recipient_user_id,
     'queued_at',to_char(queued_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'))
     order by queued_at,id) filter(where n<=p_limit),'[]'::jsonb))
 into result from numbered;
 return result;
end $$;
revoke execute on function public.artales_list_pending_qr_communication_documents(integer,timestamptz,uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.artales_list_pending_qr_communication_documents(integer,timestamptz,uuid)
 to service_role;
