-- C4c.3: disposable PG17 candidate, not a migration or dispatch authority.
-- Raw address is present only inside private exact payload. Retention and
-- account closure policy must be approved before live use.
create table artales_legal_private.qr_communication_email_envelopes (
 queue_id uuid primary key references artales_legal_private.qr_communication_email_jobs(queue_id) on delete restrict,
 payload_utf8 bytea not null check(octet_length(payload_utf8) between 2 and 6291456),
 payload_sha256 text generated always as (encode(sha256(payload_utf8),'hex')) stored,
 email_confirmed_at timestamptz not null check(isfinite(email_confirmed_at)),
 contact_observed_at timestamptz not null check(isfinite(contact_observed_at)),
 pinned_at timestamptz not null check(isfinite(pinned_at)),
 check(email_confirmed_at<=contact_observed_at and contact_observed_at<=pinned_at)
);
alter table artales_legal_private.qr_communication_email_envelopes enable row level security;
revoke all on artales_legal_private.qr_communication_email_envelopes from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_communication_email_envelopes to service_role;
grant insert(queue_id,payload_utf8,email_confirmed_at,contact_observed_at) on artales_legal_private.qr_communication_email_envelopes to service_role;
create trigger artales_no_qr_email_envelope_rewrite before update or delete on artales_legal_private.qr_communication_email_envelopes
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_qr_email_envelope_truncate before truncate on artales_legal_private.qr_communication_email_envelopes
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Service Auth lookup is trusted attestation. SQL independently binds
-- current active profile, owner, job, allowed fields and attachment.
create function artales_legal_private.guard_qr_email_envelope() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare j artales_legal_private.qr_communication_email_jobs%rowtype;
 q artales_legal_private.qr_communication_queue%rowtype;
 d artales_legal_private.qr_communication_documents%rowtype;
 raw json; body jsonb; attachment jsonb; addr text; subject_expected text; filename_expected text;
begin
 select * into j from artales_legal_private.qr_communication_email_jobs where queue_id=new.queue_id;
 if not found then raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard'; end if;
 select * into strict q from artales_legal_private.qr_communication_queue where id=j.queue_id;
 select * into strict d from artales_legal_private.qr_communication_documents where queue_id=j.queue_id;
 new.pinned_at:=clock_timestamp();
 if new.payload_utf8 is null or octet_length(new.payload_utf8) not between 2 and 6291456
 or new.email_confirmed_at is null or not isfinite(new.email_confirmed_at)
 or new.contact_observed_at is null or not isfinite(new.contact_observed_at)
 or new.email_confirmed_at>new.contact_observed_at or new.contact_observed_at<j.queued_at
 or new.contact_observed_at>new.pinned_at
 or j.recipient_user_id is distinct from q.recipient_user_id or j.document_sha256 is distinct from d.document_sha256
 then raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard'; end if;
 begin
   raw:=convert_from(new.payload_utf8,'UTF8')::json;
   body:=raw::jsonb;
 exception when data_exception then
   raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard';
 end;
 if jsonb_typeof(body) is distinct from 'object' then
   raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard'; end if;
 if not(body ?& array['from','to','reply_to','subject','text','html','attachments'])
 or (select count(*) from json_each(raw))<>7
 or (select count(*) from jsonb_object_keys(body))<>7
 or body->>'from' is distinct from 'ARTales <notifications@artales.net>'
 or body->>'reply_to' is distinct from 'info@artales.net'
 or jsonb_typeof(body->'to') is distinct from 'array'
 or jsonb_typeof(body->'attachments') is distinct from 'array'
 or jsonb_typeof(body->'subject') is distinct from 'string'
 or jsonb_typeof(body->'text') is distinct from 'string'
 or jsonb_typeof(body->'html') is distinct from 'string'
 then raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard'; end if;
 if jsonb_array_length(body->'to')<>1 or jsonb_array_length(body->'attachments')<>1
 or jsonb_typeof(body->'to'->0) is distinct from 'string'
 or jsonb_typeof(body->'attachments'->0) is distinct from 'object'
 then raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard'; end if;
 addr:=body->'to'->>0;
 attachment:=body->'attachments'->0;
 filename_expected:='ARTales-order-'||q.order_id||case q.kind when 'seller_acceptance' then '-seller-acceptance-v1.txt' else '-payment-receipt-v1.txt' end;
 subject_expected:=case when q.locale='cs' and q.kind='seller_acceptance' then 'ARTales – potvrzení přijetí objednávky'
 when q.locale='cs' then 'ARTales – potvrzení ověřené platby'
 when q.kind='seller_acceptance' then 'ARTales – order acceptance confirmation' else 'ARTales – verified payment confirmation' end;
 if addr is null or length(addr)>254 or addr !~ '^[^[:space:][:cntrl:]@,;<>]+@[^[:space:][:cntrl:]@,;<>]+$'
 or not exists(select 1 from public.profiles p join public.orders o on o.user_id=p.id
     where p.id=j.recipient_user_id and p.is_active and p.email=addr and o.id=q.order_id and o.provider='manual_qr')
 or body->>'subject' is distinct from subject_expected
 or octet_length(body->>'text') not between 1 and 32768 or octet_length(body->>'html') not between 1 and 65536
 or not(attachment ?& array['filename','content'])
 or (select count(*) from json_each(raw->'attachments'->0))<>2
 or (select count(*) from jsonb_object_keys(attachment))<>2
 or jsonb_typeof(attachment->'filename') is distinct from 'string'
 or jsonb_typeof(attachment->'content') is distinct from 'string'
 or attachment->>'filename' is distinct from filename_expected
 or attachment->>'content' is distinct from replace(encode(d.content_utf8,'base64'),chr(10),'')
 then raise exception 'QR email envelope invalid' using errcode='23514',constraint='qr_email_envelope_guard'; end if;
 return new;
end $$;
revoke execute on function artales_legal_private.guard_qr_email_envelope() from public,anon,authenticated,service_role;
create trigger artales_guard_qr_email_envelope before insert on artales_legal_private.qr_communication_email_envelopes
 for each row execute function artales_legal_private.guard_qr_email_envelope();

create function public.artales_pin_qr_document_email(
 p_queue_id uuid,p_order_id uuid,p_recipient_user_id uuid,p_document_sha256 text,
 p_payload_json text,p_payload_sha256 text,p_email_confirmed_at timestamptz,p_contact_observed_at timestamptz)
 returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare j artales_legal_private.qr_communication_email_jobs%rowtype;
 e artales_legal_private.qr_communication_email_envelopes%rowtype;
 bytes bytea; guard_constraint text;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Email envelope pin requires READ COMMITTED' using errcode='25000'; end if;
 select * into j from artales_legal_private.qr_communication_email_jobs where queue_id=p_queue_id;
 if not found or p_recipient_user_id is distinct from j.recipient_user_id
 or p_document_sha256 is distinct from j.document_sha256
 or not exists(select 1 from artales_legal_private.qr_communication_queue q where q.id=j.queue_id and q.order_id=p_order_id)
 then return jsonb_build_object('ok',false,'code','job_mismatch'); end if;
 if p_payload_json is null or octet_length(p_payload_json) not between 2 and 6291456
 or p_payload_sha256 is null or p_payload_sha256 !~ '^[a-f0-9]{64}$'
 or p_email_confirmed_at is null or not isfinite(p_email_confirmed_at)
 or p_contact_observed_at is null or not isfinite(p_contact_observed_at)
 or p_email_confirmed_at>p_contact_observed_at or p_contact_observed_at<j.queued_at or p_contact_observed_at>clock_timestamp()
 then return jsonb_build_object('ok',false,'code','invalid_envelope'); end if;
 bytes:=convert_to(p_payload_json,'UTF8');
 if encode(sha256(bytes),'hex') is distinct from p_payload_sha256 then
   return jsonb_build_object('ok',false,'code','invalid_envelope'); end if;
 select * into e from artales_legal_private.qr_communication_email_envelopes where queue_id=j.queue_id;
 if not found then
   begin
     insert into artales_legal_private.qr_communication_email_envelopes(queue_id,payload_utf8,email_confirmed_at,contact_observed_at)
       values(j.queue_id,bytes,p_email_confirmed_at,p_contact_observed_at) on conflict(queue_id) do nothing;
   exception when check_violation then
     get stacked diagnostics guard_constraint=constraint_name;
     if guard_constraint is distinct from 'qr_email_envelope_guard' then raise; end if;
     return jsonb_build_object('ok',false,'code','invalid_envelope');
   end;
   select * into strict e from artales_legal_private.qr_communication_email_envelopes where queue_id=j.queue_id;
 end if;
 -- Historical pin acknowledgement is not permission to send.
 if e.payload_utf8 is distinct from bytes or e.payload_sha256 is distinct from p_payload_sha256
 or e.email_confirmed_at is distinct from p_email_confirmed_at then
   return jsonb_build_object('ok',false,'code','envelope_conflict'); end if;
 return jsonb_build_object('ok',true,'code','email_envelope_pinned','queue_id',j.queue_id,
   'document_sha256',j.document_sha256,'payload_sha256',e.payload_sha256,
   'idempotency_key','qr-document-email/v1/'||j.queue_id,'pinned_at',e.pinned_at);
end $$;

create function public.artales_read_pinned_qr_document_email(p_queue_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select jsonb_build_object('ok',true,'code','email_envelope_pinned','queue_id',e.queue_id,
  'order_id',q.order_id,'recipient_user_id',j.recipient_user_id,'document_sha256',j.document_sha256,
  'template_version',j.template_version,'envelope_version','artales-qr-resend-envelope-v1',
  'email_confirmed_at',e.email_confirmed_at,'contact_observed_at',e.contact_observed_at,'pinned_at',e.pinned_at,
  'payload_json',convert_from(e.payload_utf8,'UTF8'),'payload_sha256',e.payload_sha256,
  'idempotency_key','qr-document-email/v1/'||e.queue_id)
 from artales_legal_private.qr_communication_email_envelopes e
 join artales_legal_private.qr_communication_email_jobs j on j.queue_id=e.queue_id
 join artales_legal_private.qr_communication_queue q on q.id=e.queue_id
 where e.queue_id=p_queue_id
$$;
revoke execute on function public.artales_pin_qr_document_email(uuid,uuid,uuid,text,text,text,timestamptz,timestamptz),
 public.artales_read_pinned_qr_document_email(uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_pin_qr_document_email(uuid,uuid,uuid,text,text,text,timestamptz,timestamptz),
 public.artales_read_pinned_qr_document_email(uuid) to service_role;
