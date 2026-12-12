-- Isolated C3a.5a extension after validated C3a.4c.1; NOT a migration.
-- Read-only recovery path for the authenticated server. No GET creates an
-- order or review. Confirmed recovery takes precedence over expired terms.
create function public.artales_read_own_qr_contract_review(p_user_id uuid,p_review_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_reviews%rowtype;
 c artales_legal_private.qr_confirmations%rowtype; at_time timestamptz:=statement_timestamp();
begin
 select qr.* into q from artales_legal_private.qr_reviews qr join public.profiles p
 on p.id=qr.user_id and p.is_active
 where qr.id=p_review_id and qr.user_id=p_user_id;
 if not found then return jsonb_build_object('ok',false,'code','review_unavailable'); end if;
 select * into c from artales_legal_private.qr_confirmations where review_id=q.id;
 if found then
   if not artales_legal_private.qr_order_matches_review(c.order_id,q.id)
     then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
   return jsonb_build_object('ok',true,'code','order_confirmed','review_id',q.id,'review_digest',q.review_digest,
     'order_id',c.order_id,'evidence_id',c.id,'confirmed_at',c.confirmed_at);
 end if;
 if q.expires_at<=at_time or q.bundle is distinct from artales_legal_private.current_qr_bundle(q.locale,at_time)
   then return jsonb_build_object('ok',false,'code','stale_review'); end if;
 return jsonb_build_object('ok',true,'code','review_prepared','review',artales_legal_private.qr_review_display(q.id));
end $$;
revoke execute on function public.artales_read_own_qr_contract_review(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_own_qr_contract_review(uuid,uuid) to service_role;

-- Also fence changing another provider into manual_qr; an UPDATE must not
-- become an alternate way to open an unconfirmed QR order.
create or replace function artales_legal_private.require_qr_evidence() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare q uuid; o uuid;
begin
 if tg_table_name='orders' then
   o:=new.id;
   select review_id into q from artales_legal_private.qr_confirmations where order_id=o;
   if new.provider='manual_qr' and q is null and
      (tg_op='INSERT' or (tg_op='UPDATE' and old.provider is distinct from 'manual_qr')) then
     raise exception 'New QR order requires atomic legal evidence' using errcode='23514';
   end if;
   if tg_op='UPDATE' and old.id is distinct from new.id then
     if exists(select 1 from artales_legal_private.qr_confirmations where order_id=old.id)
       then raise exception 'Confirmed order identity immutable' using errcode='23514'; end if;
   end if;
   if q is not null and not artales_legal_private.qr_order_matches_review(o,q) then
     raise exception 'Confirmed QR order terms immutable' using errcode='23514'; end if;
 else
   if tg_op<>'INSERT' then
     select review_id into q from artales_legal_private.qr_confirmations where order_id=old.order_id;
     if q is not null and not artales_legal_private.qr_order_matches_review(old.order_id,q) then
       raise exception 'Confirmed QR order items immutable' using errcode='23514'; end if;
   end if;
   if tg_op<>'DELETE' then
     select review_id into q from artales_legal_private.qr_confirmations where order_id=new.order_id;
     if q is not null and not artales_legal_private.qr_order_matches_review(new.order_id,q) then
       raise exception 'Confirmed QR order items immutable' using errcode='23514'; end if;
   end if;
 end if;
 return null;
end $$;

-- A missing field or JSON null must fail rather than exploit CHECK's UNKNOWN.
alter table artales_legal_private.merchant_versions add constraint legal_merchant_snapshot_complete check (
 coalesce(jsonb_typeof(snapshot->'id')='string' and jsonb_typeof(snapshot->'brand')='string'
 and length(btrim(snapshot->>'brand'))>0 and jsonb_typeof(snapshot->'legalName')='string'
 and jsonb_typeof(snapshot->'registrationNumber')='string' and jsonb_typeof(snapshot->'street')='string'
 and jsonb_typeof(snapshot->'postalCode')='string' and jsonb_typeof(snapshot->'city')='string'
 and jsonb_typeof(snapshot->'countryCode')='string' and jsonb_typeof(snapshot->'email')='string'
 and jsonb_typeof(snapshot->'phone')='string',false)
);
