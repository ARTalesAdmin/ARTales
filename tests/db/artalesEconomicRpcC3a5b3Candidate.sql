-- C3a.5b.3a isolated PG17 candidate, not a production migration.
-- Evidence of an already verified payment, not a second accounting ledger.
create table artales_legal_private.qr_payment_receipts (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null unique references public.orders(id) on delete restrict,
 acceptance_id uuid not null unique references artales_legal_private.qr_seller_acceptances(id) on delete restrict,
 provider_payment_id text not null unique check(length(btrim(provider_payment_id)) between 1 and 200),
 amount_minor integer not null check(amount_minor>0),
 currency text not null check(currency in ('CZK','EUR')),
 verified_at timestamptz not null check(isfinite(verified_at)),
 fulfilled_at timestamptz not null check(isfinite(fulfilled_at)),
 issued_at timestamptz not null check(isfinite(issued_at)),
 received_at timestamptz check(received_at is null),
 issued_at_credit integer not null check(issued_at_credit>=0),
 emission_id uuid,
 check(verified_at=fulfilled_at and issued_at>=verified_at),
 check((issued_at_credit=0 and emission_id is null) or (issued_at_credit>0 and emission_id is not null))
);
alter table artales_legal_private.qr_payment_receipts enable row level security;
revoke all on artales_legal_private.qr_payment_receipts from public,anon,authenticated,service_role;
grant select,insert on artales_legal_private.qr_payment_receipts to service_role;
create trigger artales_no_receipt_rewrite before update or delete on artales_legal_private.qr_payment_receipts
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_receipt_truncate before truncate on artales_legal_private.qr_payment_receipts
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Derive all fields from the authoritative C1 graph, never supplied amount.
create function artales_legal_private.guard_qr_payment_receipt() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare o public.orders%rowtype;
 c artales_legal_private.qr_confirmations%rowtype;
 q artales_legal_private.qr_reviews%rowtype;
 a artales_legal_private.qr_seller_acceptances%rowtype;
 pay jsonb; fulfillment jsonb; checked_at timestamptz; credits integer; emission uuid;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'QR receipt requires READ COMMITTED' using errcode='25000'; end if;
 select * into strict o from public.orders where id=new.order_id for update;
 select * into c from artales_legal_private.qr_confirmations where order_id=o.id;
 if not found then raise exception 'Receipt requires recorded customer confirmation' using errcode='23514'; end if;
 select * into strict q from artales_legal_private.qr_reviews where id=c.review_id;
 select * into a from artales_legal_private.qr_seller_acceptances where confirmation_id=c.id;
 if not found then raise exception 'Receipt requires recorded seller acceptance' using errcode='23514'; end if;
 pay:=o.metadata->'economic_payment_v1';
 fulfillment:=o.metadata->'economic_fulfillment_v1';
 checked_at:=(o.metadata->>'payment_verified_at')::timestamptz;
 new.issued_at:=clock_timestamp();
 if o.provider is distinct from 'manual_qr' or o.status is distinct from 'fulfilled' or o.payment_status is distinct from 'paid'
   or nullif(btrim(o.provider_payment_id),'') is null or o.paid_at is null or o.cancelled_at is not null
   or checked_at is null or not isfinite(checked_at) or checked_at<transaction_timestamp()
   or checked_at<a.accepted_at or checked_at>new.issued_at or o.fulfilled_at is distinct from checked_at
   or not artales_legal_private.qr_order_matches_review(o.id,q.id)
   or not coalesce(pay @> jsonb_build_object('order_id',o.id,'provider','manual_qr',
       'amount_minor',o.total_amount_cents,'currency',o.currency,
       'verification_method','admin_attestation','received_at',null),false)
   or not coalesce(fulfillment @> jsonb_build_object('ok',true,'code','fulfilled','order_id',o.id),false)
   or not exists(select 1 from public.profiles p where p.id::text=o.metadata->>'payment_verified_by_user_id'
     and p.is_active and p.role::text='admin')
   or not exists(select 1 from public.order_items i where i.order_id=o.id and i.fulfillment_status='fulfilled')
 then raise exception 'Receipt requires new verified fulfillment and matching original evidence' using errcode='23514'; end if;
 credits:=coalesce((q.offer->>'credit_amount')::integer,0);
 if fulfillment->'issued_at_credit' is distinct from to_jsonb(credits) then
   raise exception 'Receipt credit amount mismatch' using errcode='23514'; end if;
 if credits>0 then
   emission:=(fulfillment->>'emission_id')::uuid;
   if emission is null or not exists(select 1 from public.reader_credit_ledger l where l.id=emission
      and l.user_id=o.user_id and l.credit_type='at_credit' and l.source='purchase' and l.amount=credits
      and l.metadata @> jsonb_build_object('order_id',o.id,'emission_kind','purchase','payment_method','manual_qr'))
   then raise exception 'Receipt requires matching AT emission' using errcode='23514'; end if;
 else
   if fulfillment->'emission_id' is distinct from 'null'::jsonb
      or exists(select 1 from public.reader_credit_ledger l where l.credit_type='at_credit' and l.source='purchase'
        and l.metadata->>'order_id'=o.id::text)
   then raise exception 'Support receipt cannot include AT issuance' using errcode='23514'; end if;
 end if;
 new.acceptance_id:=a.id;
 new.provider_payment_id:=o.provider_payment_id;
 new.amount_minor:=o.total_amount_cents;
 new.currency:=o.currency;
 new.verified_at:=checked_at;
 new.fulfilled_at:=o.fulfilled_at;
 new.received_at:=null; -- actual bank arrival is not recorded by C1
 new.issued_at_credit:=credits;
 new.emission_id:=emission;
 return new;
end $$;
create trigger artales_guard_qr_payment_receipt before insert on artales_legal_private.qr_payment_receipts
 for each row execute function artales_legal_private.guard_qr_payment_receipt();

-- The original fulfillment transaction writes the item and emission first.
-- If the receipt insert fails, all of these writes roll back together.
create function artales_legal_private.record_qr_payment_receipt() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if new.provider='manual_qr' and new.status='fulfilled' and old.status is distinct from 'fulfilled'
   and exists(select 1 from artales_legal_private.qr_confirmations c where c.order_id=new.id)
   and not exists(select 1 from artales_legal_private.qr_payment_receipts r where r.order_id=new.id)
 then
   if old.metadata ? 'economic_fulfillment_v1' or old.fulfilled_at is not null then
     raise exception 'Historical fulfillment cannot acquire a new receipt' using errcode='23514'; end if;
   insert into artales_legal_private.qr_payment_receipts(order_id) values(new.id);
 end if;
 return new;
end $$;
create trigger artales_record_qr_payment_receipt after update on public.orders
 for each row execute function artales_legal_private.record_qr_payment_receipt();

-- Corrections can change status and append correction metadata, but cannot
-- replace the source proof of the original receipt.
create function artales_legal_private.preserve_qr_payment_receipt_source() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if exists(select 1 from artales_legal_private.qr_payment_receipts r where r.order_id=old.id)
 and (new.provider_payment_id is distinct from old.provider_payment_id
   or new.paid_at is distinct from old.paid_at or new.fulfilled_at is distinct from old.fulfilled_at
   or new.metadata->'economic_payment_v1' is distinct from old.metadata->'economic_payment_v1'
   or new.metadata->'economic_fulfillment_v1' is distinct from old.metadata->'economic_fulfillment_v1'
   or new.metadata->'payment_verified_at' is distinct from old.metadata->'payment_verified_at'
   or new.metadata->'payment_verified_by_user_id' is distinct from old.metadata->'payment_verified_by_user_id')
 then raise exception 'Original verified payment evidence is immutable' using errcode='23514'; end if;
 return new;
end $$;
create trigger artales_preserve_qr_receipt_source before update on public.orders
 for each row execute function artales_legal_private.preserve_qr_payment_receipt_source();

create function public.artales_read_own_qr_payment_receipt(p_user_id uuid,p_order_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare a jsonb; r artales_legal_private.qr_payment_receipts%rowtype;
begin
 a:=public.artales_read_own_qr_seller_acceptance(p_user_id,p_order_id);
 if a->>'ok' is distinct from 'true' then return a; end if;
 select * into r from artales_legal_private.qr_payment_receipts
 where order_id=p_order_id and acceptance_id=(a->>'acceptance_id')::uuid;
 if not found then return jsonb_build_object('ok',false,'code','payment_receipt_unavailable'); end if;
 return jsonb_build_object('ok',true,'code','payment_receipt_recorded','order_id',r.order_id,
   'receipt_id',r.id,'amount_minor',r.amount_minor,'currency',r.currency,'verified_at',r.verified_at,
   'fulfilled_at',r.fulfilled_at,'issued_at',r.issued_at,'received_at',r.received_at,
   'verification_method','admin_attestation','issued_at_credit',r.issued_at_credit,'seller_acceptance',a);
end $$;
revoke execute on function artales_legal_private.guard_qr_payment_receipt(),
 artales_legal_private.record_qr_payment_receipt(),artales_legal_private.preserve_qr_payment_receipt_source()
 from public,anon,authenticated,service_role;
revoke execute on function public.artales_read_own_qr_payment_receipt(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_own_qr_payment_receipt(uuid,uuid) to service_role;
