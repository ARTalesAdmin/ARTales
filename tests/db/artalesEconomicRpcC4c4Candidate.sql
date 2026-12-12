-- C4c.4 disposable PG17 candidate. One automatic attempt per pinned
-- envelope. No live dispatch, automatic retry or delivery assertion.
create table artales_legal_private.qr_email_attempts (
 queue_id uuid primary key references artales_legal_private.qr_communication_email_envelopes(queue_id) on delete restrict,
 attempt_id uuid not null unique default gen_random_uuid(),
 payload_sha256 text not null check(payload_sha256 ~ '^[a-f0-9]{64}$'),
 email_confirmed_at timestamptz not null check(isfinite(email_confirmed_at)),
 contact_observed_at timestamptz not null check(isfinite(contact_observed_at)),
 started_at timestamptz not null check(isfinite(started_at)),
 check(email_confirmed_at<=contact_observed_at and contact_observed_at<=started_at)
);
create table artales_legal_private.qr_email_attempt_results (
 attempt_id uuid primary key references artales_legal_private.qr_email_attempts(attempt_id) on delete restrict,
 outcome text not null check(outcome in ('provider_accepted','unknown','not_sent')),
 provider_message_id uuid unique,
 recorded_at timestamptz not null default clock_timestamp() check(isfinite(recorded_at)),
 check((outcome='provider_accepted')=(provider_message_id is not null))
);
alter table artales_legal_private.qr_email_attempts enable row level security;
alter table artales_legal_private.qr_email_attempt_results enable row level security;
revoke all on artales_legal_private.qr_email_attempts,artales_legal_private.qr_email_attempt_results from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_email_attempts,artales_legal_private.qr_email_attempt_results to service_role;
grant insert(queue_id,payload_sha256,email_confirmed_at,contact_observed_at) on artales_legal_private.qr_email_attempts to service_role;
grant insert(attempt_id,outcome,provider_message_id) on artales_legal_private.qr_email_attempt_results to service_role;
create trigger artales_no_email_attempt_rewrite before update or delete on artales_legal_private.qr_email_attempts
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_email_attempt_truncate before truncate on artales_legal_private.qr_email_attempts
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_email_result_rewrite before update or delete on artales_legal_private.qr_email_attempt_results
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_email_result_truncate before truncate on artales_legal_private.qr_email_attempt_results
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Service Auth observation is trusted; independently check the pinned
-- destination still matches the active profile and exact envelope.
create function artales_legal_private.guard_qr_email_attempt() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 new.started_at:=clock_timestamp();
 if new.contact_observed_at is null or new.contact_observed_at>new.started_at
 or new.contact_observed_at<new.started_at-interval '60 seconds'
 or not exists(
   select 1 from artales_legal_private.qr_communication_email_envelopes e
   join artales_legal_private.qr_communication_email_jobs j on j.queue_id=e.queue_id
   join artales_legal_private.qr_communication_queue q on q.id=e.queue_id
   join public.profiles p on p.id=j.recipient_user_id and p.is_active
   join public.orders o on o.id=q.order_id and o.user_id=p.id and o.provider='manual_qr'
   where e.queue_id=new.queue_id and e.payload_sha256=new.payload_sha256
    and e.email_confirmed_at=new.email_confirmed_at and e.pinned_at<=new.contact_observed_at
    and p.email=(convert_from(e.payload_utf8,'UTF8')::jsonb->'to'->>0)
 )
 then raise exception 'QR email dispatch contact or envelope mismatch' using errcode='23514',constraint='qr_email_attempt_guard'; end if;
 return new;
end $$;
revoke execute on function artales_legal_private.guard_qr_email_attempt() from public,anon,authenticated,service_role;
create trigger artales_guard_qr_email_attempt before insert on artales_legal_private.qr_email_attempts
 for each row execute function artales_legal_private.guard_qr_email_attempt();

-- Only the INSERT winner receives new attempt authority. Even the same
-- request replay never gets another permission to call the provider.
create function public.artales_begin_qr_email_attempt(
 p_queue_id uuid,p_order_id uuid,p_recipient_user_id uuid,p_payload_sha256 text,
 p_email_confirmed_at timestamptz,p_contact_observed_at timestamptz)
 returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare a artales_legal_private.qr_email_attempts%rowtype; guard_constraint text;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Email attempt requires READ COMMITTED' using errcode='25000'; end if;
 if not exists(select 1 from artales_legal_private.qr_communication_email_jobs j
   join artales_legal_private.qr_communication_queue q on q.id=j.queue_id
   join artales_legal_private.qr_communication_email_envelopes e on e.queue_id=j.queue_id
   where j.queue_id=p_queue_id and q.order_id=p_order_id and j.recipient_user_id=p_recipient_user_id
   and e.payload_sha256=p_payload_sha256)
 then return jsonb_build_object('ok',false,'code','envelope_mismatch'); end if;
 if exists(select 1 from artales_legal_private.qr_email_attempts where queue_id=p_queue_id)
 then return jsonb_build_object('ok',false,'code','attempt_exists'); end if;
 begin
   insert into artales_legal_private.qr_email_attempts(queue_id,payload_sha256,email_confirmed_at,contact_observed_at)
   values(p_queue_id,p_payload_sha256,p_email_confirmed_at,p_contact_observed_at)
   on conflict(queue_id) do nothing returning * into a;
 exception when check_violation then
   get stacked diagnostics guard_constraint=constraint_name;
   if guard_constraint is distinct from 'qr_email_attempt_guard' then raise; end if;
   return jsonb_build_object('ok',false,'code','contact_review_required');
 end;
 if not found then return jsonb_build_object('ok',false,'code','attempt_exists'); end if;
 return jsonb_build_object('ok',true,'code','email_attempt_started','queue_id',a.queue_id,'attempt_id',a.attempt_id,
 'payload_sha256',a.payload_sha256,'started_at',a.started_at);
end $$;

-- Internal trusted transport reports the outcome, not proof of delivery.
-- No raw provider error/body/recipient duplicated into this evidence.
create function public.artales_record_qr_email_attempt_result(
 p_queue_id uuid,p_attempt_id uuid,p_payload_sha256 text,p_outcome text,p_provider_message_id uuid)
 returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare r artales_legal_private.qr_email_attempt_results%rowtype; conflict_constraint text;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Email result requires READ COMMITTED' using errcode='25000'; end if;
 if not exists(select 1 from artales_legal_private.qr_email_attempts a
 where a.queue_id=p_queue_id and a.attempt_id=p_attempt_id and a.payload_sha256=p_payload_sha256)
 then return jsonb_build_object('ok',false,'code','attempt_mismatch'); end if;
 if p_outcome is null or p_outcome not in ('provider_accepted','unknown','not_sent')
 or (p_outcome='provider_accepted') is distinct from (p_provider_message_id is not null)
 then return jsonb_build_object('ok',false,'code','invalid_result'); end if;
 begin
   insert into artales_legal_private.qr_email_attempt_results(attempt_id,outcome,provider_message_id)
   values(p_attempt_id,p_outcome,p_provider_message_id) on conflict(attempt_id) do nothing;
 exception when unique_violation then
   get stacked diagnostics conflict_constraint=constraint_name;
   if conflict_constraint is distinct from 'qr_email_attempt_results_provider_message_id_key' then raise; end if;
   return jsonb_build_object('ok',false,'code','result_conflict');
 end;
 select * into strict r from artales_legal_private.qr_email_attempt_results where attempt_id=p_attempt_id;
 if r.outcome is distinct from p_outcome or r.provider_message_id is distinct from p_provider_message_id
 then return jsonb_build_object('ok',false,'code','result_conflict'); end if;
 return jsonb_build_object('ok',true,'code','email_attempt_result_recorded','queue_id',p_queue_id,
 'attempt_id',r.attempt_id,'outcome',r.outcome,'provider_message_id',r.provider_message_id,'recorded_at',r.recorded_at);
end $$;
create function public.artales_read_qr_email_attempt(p_queue_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select jsonb_build_object('queue_id',a.queue_id,'attempt_id',a.attempt_id,'payload_sha256',a.payload_sha256,
 'started_at',a.started_at,'outcome',coalesce(r.outcome,'unconfirmed'),'provider_message_id',r.provider_message_id,'recorded_at',r.recorded_at)
 from artales_legal_private.qr_email_attempts a left join artales_legal_private.qr_email_attempt_results r on r.attempt_id=a.attempt_id
 where a.queue_id=p_queue_id
$$;
revoke execute on function public.artales_begin_qr_email_attempt(uuid,uuid,uuid,text,timestamptz,timestamptz),
 public.artales_record_qr_email_attempt_result(uuid,uuid,text,text,uuid),public.artales_read_qr_email_attempt(uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.artales_begin_qr_email_attempt(uuid,uuid,uuid,text,timestamptz,timestamptz),
 public.artales_record_qr_email_attempt_result(uuid,uuid,text,text,uuid),public.artales_read_qr_email_attempt(uuid)
 to service_role;
