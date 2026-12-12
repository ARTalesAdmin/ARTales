-- C3a.5b.4.3: atomic Inbox availability notice for each newly stored QR TXT.
-- Disposable PG17 candidate only. No external send, no legal delivery claim,
-- no reconstructed history or change to economic/payment authority.
alter table public.artales_inbox_messages
 add column qr_order_id uuid references public.orders(id) on delete restrict;
alter table public.artales_inbox_messages add constraint artales_inbox_qr_document_link_check
 check ((qr_order_id is null and delivery_key not like 'qr-document:v1:%')
   or (qr_order_id is not null and delivery_key ~ '^qr-document:v1:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and category='transaction' and destination is null and not action_required));

-- Existing authenticated RLS and invoker ownership boundary remain in force.
-- No new recipient input, arbitrary URL or access to the private documents.
create or replace function public.artales_read_inbox(p_before_at timestamptz,p_before_id uuid,p_limit integer)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with permitted as (
    select 1 from public.profiles p where p.id=(select auth.uid()) and p.is_active is true
      and p_limit between 1 and 50 and ((p_before_at is null)=(p_before_id is null))
  ), windowed as (
    select m.id,m.category,m.subject_cs,m.subject_en,m.body_cs,m.body_en,m.destination,m.action_required,
      m.created_at,r.read_at,m.qr_order_id
    from public.artales_inbox_messages m left join public.artales_inbox_read_receipts r
      on r.message_id=m.id and r.user_id=m.user_id
    where m.user_id=(select auth.uid()) and exists(select 1 from permitted)
      and (p_before_at is null or (m.created_at,m.id)<(p_before_at,p_before_id))
    order by m.created_at desc,m.id desc limit (least(greatest(coalesce(p_limit,1),1),50)+1)
  ), page as (
    select * from windowed order by created_at desc,id desc limit least(greatest(coalesce(p_limit,1),1),50)
  )
  select case when not exists(select 1 from permitted) then jsonb_build_object('ok',false,'code','invalid_inbox_request')
    else jsonb_build_object('ok',true,'messages',coalesce((select jsonb_agg(to_jsonb(page) order by created_at desc,id desc) from page),'[]'::jsonb),
      'has_more',(select count(*)>p_limit from windowed)) end
$$;

-- Reserve the document notice namespace. Even a direct trusted-service
-- message insert must refer to an existing stored copy and its actual owner.
create function artales_legal_private.guard_qr_document_inbox_notice() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if new.qr_order_id is not null or new.delivery_key like 'qr-document:v1:%' then
   if not exists(
     select 1 from artales_legal_private.qr_communication_queue q
       join artales_legal_private.qr_communication_documents d on d.queue_id=q.id
       join public.orders o on o.id=q.order_id and o.user_id=q.recipient_user_id
     where new.delivery_key='qr-document:v1:'||q.id and q.order_id=new.qr_order_id
       and q.recipient_user_id=new.user_id and o.provider='manual_qr'
       and new.created_at=d.materialized_at and new.available_at=d.materialized_at
   ) then raise exception 'QR document notice requires matching stored copy' using errcode='23514'; end if;
 end if;
 return new;
end $$;
revoke execute on function artales_legal_private.guard_qr_document_inbox_notice() from public,anon,authenticated,service_role;
create trigger artales_guard_qr_document_inbox_notice before insert on public.artales_inbox_messages
 for each row execute function artales_legal_private.guard_qr_document_inbox_notice();

create function artales_legal_private.notify_qr_document_available() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_communication_queue%rowtype;
begin
 select * into strict q from artales_legal_private.qr_communication_queue where id=new.queue_id;
 -- The existing service-only store authority may append Inbox messages.
 -- No active-login requirement for recording availability: existing Inbox
 -- RLS hides messages from inactive accounts until reactivation.
 insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,
   subject_cs,subject_en,body_cs,body_en,created_at,available_at,qr_order_id)
 values(q.recipient_user_id,'qr-document:v1:'||q.id,'transaction',1,
   case q.kind when 'seller_acceptance' then 'Potvrzení přijetí objednávky' else 'Potvrzení ověřené platby' end,
   case q.kind when 'seller_acceptance' then 'Order acceptance confirmation' else 'Verified payment confirmation' end,
   case q.kind when 'seller_acceptance' then
     'Uložené potvrzení přijetí objednávky je k dispozici v detailu objednávky. Můžete si stáhnout vlastní kopii.'
     else 'Uložené potvrzení ověřené platby je k dispozici v detailu objednávky. Zachycuje původní platbu, nikoli pozdější změny nebo vrácení peněz.' end,
   case q.kind when 'seller_acceptance' then
     'Your stored order acceptance is available in the order details. You can download your own copy.'
     else 'Your stored verified payment confirmation is available in the order details. It records the original payment, not later changes or refunds.' end,
   new.materialized_at,new.materialized_at,q.order_id);
 return new;
end $$;
revoke execute on function artales_legal_private.notify_qr_document_available() from public,anon,authenticated,service_role;
create trigger artales_notify_qr_document_available after insert on artales_legal_private.qr_communication_documents
 for each row execute function artales_legal_private.notify_qr_document_available();
-- A replay uses ON CONFLICT DO NOTHING at the document store and never fires
-- this AFTER INSERT twice. A failed notice rolls the document insert back.
-- A colliding reserved key is an integrity failure, not a silent success.
-- Deliberately no retrospective notices for existing stored documents.
