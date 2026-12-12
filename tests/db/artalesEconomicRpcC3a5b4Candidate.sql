-- C3a.5b.4.1: transactional communication source/outbox, isolated PG17 only.
-- Not a migration. No mail, Inbox delivery, legal conclusion or supply claim.
create table artales_legal_private.qr_communication_queue (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete restrict,
 recipient_user_id uuid not null,
 kind text not null check(kind in ('seller_acceptance','verified_payment')),
 acceptance_id uuid not null references artales_legal_private.qr_seller_acceptances(id) on delete restrict,
 receipt_id uuid unique references artales_legal_private.qr_payment_receipts(id) on delete restrict,
 locale text not null check(locale in ('cs','en')),
 source_format text not null check(source_format='artales-qr-communication-source-v1'),
 document_format text not null,
 source_utf8 bytea not null check(octet_length(source_utf8)>0),
 source_sha256 text generated always as (encode(sha256(source_utf8),'hex')) stored,
 queued_at timestamptz not null check(isfinite(queued_at)),
 unique(order_id,kind),
 check((kind='seller_acceptance' and receipt_id is null and document_format='artales-qr-seller-acceptance-v1')
    or (kind='verified_payment' and receipt_id is not null and document_format='artales-qr-payment-receipt-v1'))
);
alter table artales_legal_private.qr_communication_queue enable row level security;
revoke all on artales_legal_private.qr_communication_queue from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_communication_queue to service_role;
create trigger artales_no_communication_queue_rewrite before update or delete on artales_legal_private.qr_communication_queue
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_communication_queue_truncate before truncate on artales_legal_private.qr_communication_queue
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Private trigger-only writer: the service role cannot fabricate queue rows.
-- Source rows are already guarded by C3a.5b.2/.3. No caller-supplied recipient,
-- document bytes or delivery time. Pin UTC JSON bytes, not a mutable JSON
-- reserialization or a claim that the eventual customer TXT/PDF was sent.
-- Do not depend on active login for recording a real payment event.
create function artales_legal_private.enqueue_qr_communication() returns trigger
 language plpgsql security definer set search_path=pg_catalog set timezone='UTC' as $$
declare a artales_legal_private.qr_seller_acceptances%rowtype;
 p artales_legal_private.qr_payment_receipts%rowtype;
 c artales_legal_private.qr_confirmations%rowtype;
 q artales_legal_private.qr_reviews%rowtype;
 review_copy jsonb; source_copy jsonb; v_kind text; v_format text;
begin
 if tg_op<>'INSERT' or tg_when<>'AFTER' then
   raise exception 'Communication source trigger mismatch' using errcode='23514'; end if;
 if tg_relid='artales_legal_private.qr_seller_acceptances'::regclass then
   a:=new;
   v_kind:='seller_acceptance'; v_format:='artales-qr-seller-acceptance-v1';
 elsif tg_relid='artales_legal_private.qr_payment_receipts'::regclass then
   p:=new;
   select * into strict a from artales_legal_private.qr_seller_acceptances where id=p.acceptance_id;
   v_kind:='verified_payment'; v_format:='artales-qr-payment-receipt-v1';
 else
   raise exception 'Communication source trigger mismatch' using errcode='23514';
 end if;
 select * into strict c from artales_legal_private.qr_confirmations where id=a.confirmation_id;
 select * into strict q from artales_legal_private.qr_reviews where id=c.review_id;
 review_copy:=artales_legal_private.qr_review_display(q.id);
 if review_copy is null or a.locale is distinct from q.locale
   or (v_kind='verified_payment' and p.order_id is distinct from c.order_id)
   or not exists(select 1 from public.orders where id=c.order_id and user_id=q.user_id and provider='manual_qr')
 then raise exception 'Communication source or recipient mismatch' using errcode='23514'; end if;
 source_copy:=jsonb_build_object('ok',true,'code','seller_acceptance_recorded',
   'order_id',c.order_id,'acceptance_id',a.id,'policy_id',a.policy_id,
   'accepted_at',a.accepted_at,'locale',a.locale,'statement_text',a.statement_text,
   'order_evidence',jsonb_build_object('ok',true,'code','order_confirmation_recorded',
     'order_id',c.order_id,'evidence_id',c.id,'confirmed_at',c.confirmed_at,
     'terms_accepted',c.terms_accepted,'binding_action_confirmed',c.binding_action_confirmed,'review',review_copy));
 if v_kind='verified_payment' then
   source_copy:=jsonb_build_object('ok',true,'code','payment_receipt_recorded','order_id',p.order_id,
     'receipt_id',p.id,'amount_minor',p.amount_minor,'currency',p.currency,
     'verified_at',p.verified_at,'fulfilled_at',p.fulfilled_at,'issued_at',p.issued_at,'received_at',p.received_at,
     'verification_method','admin_attestation','issued_at_credit',p.issued_at_credit,'seller_acceptance',source_copy);
 end if;
 insert into artales_legal_private.qr_communication_queue(order_id,recipient_user_id,kind,acceptance_id,receipt_id,
   locale,source_format,document_format,source_utf8,queued_at)
 values(c.order_id,q.user_id,v_kind,a.id,p.id,q.locale,'artales-qr-communication-source-v1',v_format,
   convert_to(source_copy::text,'UTF8'),clock_timestamp());
 return new;
end $$;
revoke execute on function artales_legal_private.enqueue_qr_communication() from public,anon,authenticated,service_role;
create trigger artales_enqueue_qr_acceptance after insert on artales_legal_private.qr_seller_acceptances
 for each row execute function artales_legal_private.enqueue_qr_communication();
create trigger artales_enqueue_qr_receipt after insert on artales_legal_private.qr_payment_receipts
 for each row execute function artales_legal_private.enqueue_qr_communication();
-- No backfill. Future materialization and communication attempts append their
-- own evidence; presence of this row alone means queued source only.
