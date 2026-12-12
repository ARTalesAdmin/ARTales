-- C4c.5a isolated candidate: signed provider events, never customer-read
-- or economic authority. The trusted server verifies the raw Svix request.
create table artales_legal_private.qr_email_delivery_events (
 event_id text primary key check(event_id ~ '^[A-Za-z0-9_-]{1,128}$'),
 provider_message_id uuid not null references artales_legal_private.qr_email_attempt_results(provider_message_id) on delete restrict,
 event_type text not null check(event_type in ('email.sent','email.delivered','email.delivery_delayed','email.bounced','email.failed','email.suppressed','email.complained')),
 event_at timestamptz not null check(isfinite(event_at)),
 payload_sha256 text not null check(payload_sha256 ~ '^[a-f0-9]{64}$'),
 recorded_at timestamptz not null default clock_timestamp() check(isfinite(recorded_at))
);
create index qr_email_delivery_events_provider_idx on artales_legal_private.qr_email_delivery_events(provider_message_id,event_at);
alter table artales_legal_private.qr_email_delivery_events enable row level security;
revoke all on artales_legal_private.qr_email_delivery_events from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_email_delivery_events to service_role;
grant insert(event_id,provider_message_id,event_type,event_at,payload_sha256) on artales_legal_private.qr_email_delivery_events to service_role;
create trigger artales_no_email_delivery_event_rewrite before update or delete on artales_legal_private.qr_email_delivery_events
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_email_delivery_event_truncate before truncate on artales_legal_private.qr_email_delivery_events
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Provider ID is the primary correlation. Recipient and subject are
-- checked against the exact pinned message, not the current profile.
-- Do not retain raw event body, address or provider error details.
create function public.artales_record_qr_email_delivery_event(
 p_event_id text,p_provider_message_id uuid,p_event_type text,p_event_at timestamptz,
 p_payload_sha256 text,p_from text,p_to text,p_subject text)
 returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare qid uuid; pinned jsonb; started timestamptz; e artales_legal_private.qr_email_delivery_events%rowtype;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Delivery evidence requires READ COMMITTED' using errcode='25000'; end if;
 if p_event_id is null or p_event_id !~ '^[A-Za-z0-9_-]{1,128}$'
 or p_provider_message_id is null or p_event_type is null
 or p_event_type not in ('email.sent','email.delivered','email.delivery_delayed','email.bounced','email.failed','email.suppressed','email.complained')
 or p_event_at is null or not isfinite(p_event_at) or p_event_at>clock_timestamp()+interval '5 minutes'
 or p_payload_sha256 is null or p_payload_sha256 !~ '^[a-f0-9]{64}$'
 then return jsonb_build_object('ok',false,'code','invalid_event'); end if;
 select a.queue_id,convert_from(env.payload_utf8,'UTF8')::jsonb,a.started_at into qid,pinned,started
 from artales_legal_private.qr_email_attempt_results r
 join artales_legal_private.qr_email_attempts a on a.attempt_id=r.attempt_id
 join artales_legal_private.qr_communication_email_envelopes env on env.queue_id=a.queue_id
 where r.provider_message_id=p_provider_message_id and r.outcome='provider_accepted';
 if not found then return jsonb_build_object('ok',false,'code','unlinked'); end if;
 if p_from is null or (p_from is distinct from pinned->>'from' and
   not(p_from='notifications@artales.net' and pinned->>'from'='ARTales <notifications@artales.net>'))
 or p_to is distinct from pinned->'to'->>0 or p_subject is distinct from pinned->>'subject'
 or p_event_at<started-interval '5 minutes'
 then return jsonb_build_object('ok',false,'code','event_mismatch'); end if;
 insert into artales_legal_private.qr_email_delivery_events(event_id,provider_message_id,event_type,event_at,payload_sha256)
 values(p_event_id,p_provider_message_id,p_event_type,p_event_at,p_payload_sha256) on conflict(event_id) do nothing;
 select * into strict e from artales_legal_private.qr_email_delivery_events where event_id=p_event_id;
 if e.provider_message_id is distinct from p_provider_message_id or e.event_type is distinct from p_event_type
 or e.event_at is distinct from p_event_at or e.payload_sha256 is distinct from p_payload_sha256
 then return jsonb_build_object('ok',false,'code','event_conflict'); end if;
 return jsonb_build_object('ok',true,'code','delivery_event_recorded','event_id',e.event_id,
 'provider_message_id',e.provider_message_id,'event_type',e.event_type,'payload_sha256',e.payload_sha256,'queue_id',qid);
end $$;

-- Distinct facts, not a mutable last-status field: late/out-of-order
-- sent or delayed events cannot erase delivery or adverse evidence.
create function public.artales_read_qr_email_delivery(p_queue_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select jsonb_build_object('queue_id',a.queue_id,'attempt_id',a.attempt_id,
 'attempt_outcome',coalesce(r.outcome,'unconfirmed'),'provider_message_id',r.provider_message_id,
 'event_count',count(e.event_id),
 'sent_observed',coalesce(bool_or(e.event_type='email.sent'),false),
 'delivery_observed',coalesce(bool_or(e.event_type='email.delivered'),false),
 'delivery_first_at',min(e.event_at) filter(where e.event_type='email.delivered'),
 'delay_observed',coalesce(bool_or(e.event_type='email.delivery_delayed'),false),
 'adverse_observed',coalesce(bool_or(e.event_type in ('email.bounced','email.failed','email.suppressed','email.complained')),false),
 'last_event_at',max(e.event_at))
 from artales_legal_private.qr_email_attempts a
 left join artales_legal_private.qr_email_attempt_results r on r.attempt_id=a.attempt_id
 left join artales_legal_private.qr_email_delivery_events e on e.provider_message_id=r.provider_message_id
 where a.queue_id=p_queue_id
 group by a.queue_id,a.attempt_id,r.outcome,r.provider_message_id
$$;
revoke execute on function public.artales_record_qr_email_delivery_event(text,uuid,text,timestamptz,text,text,text,text),
 public.artales_read_qr_email_delivery(uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_record_qr_email_delivery_event(text,uuid,text,timestamptz,text,text,text,text),
 public.artales_read_qr_email_delivery(uuid) to service_role;
