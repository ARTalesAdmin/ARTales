-- C4c/D1. Existing sealed documents are the only source; no new commercial
-- event, retrospective document or payment mutation. No background sender.
DO $artales_transactional_mail_atomic$
BEGIN
set local lock_timeout='5s';
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261225193509') then
 raise exception 'C4c requires applied C3c';
end if;

create view artales_legal_private.transactional_mail_sources as
select d.order_id as reference,d.kind,d.locale,d.issued_at,d.content,d.content_sha256 as sha256,
 case when o.user_id=q.user_id and u.email_confirmed_at is not null and p.is_active and p.profile_completed_at is not null
   and lower(p.email)=lower(u.email) then u.email else null end as recipient
from artales_legal_private.qr_issued_documents d
join artales_legal_private.qr_confirmations c on c.order_id=d.order_id
join artales_legal_private.qr_reviews q on q.id=c.review_id
left join public.orders o on o.id=d.order_id
left join public.profiles p on p.id=q.user_id
left join auth.users u on u.id=q.user_id
union all
select n.id,'withdrawal_acknowledgement',n.locale,n.submitted_at,n.acknowledgement,n.acknowledgement_sha256,n.acknowledgement_email
from artales_legal_private.withdrawal_notices n;
revoke all on artales_legal_private.transactional_mail_sources from public,anon,authenticated,service_role;

create function artales_legal_private.transactional_mail_subject(k text,l text,r uuid) returns text
language sql immutable set search_path=pg_catalog as $$
 select 'ARTales – ' || case k
 when 'contract_confirmation' then case l when 'cs' then 'Potvrzení objednávky' else 'Order confirmation' end
 when 'payment_receipt' then case l when 'cs' then 'Doklad o ověřené platbě' else 'Verified payment receipt' end
 when 'withdrawal_acknowledgement' then case l when 'cs' then 'Potvrzení přijetí odstoupení' else 'Acknowledgement of withdrawal' end
 end || ' [' || r::text || ']'
$$;
create function artales_legal_private.transactional_mail_valid_address(a text) returns boolean
language sql immutable set search_path=pg_catalog as $$
 select coalesce(length(a)<=254 and a ~ '^[^[:space:]@<>,;]+@[^[:space:]@<>,;]+\.[^[:space:]@<>,;]+$' and a !~ '[[:cntrl:]]',false)
$$;

create table artales_legal_private.transactional_mail_attempts (
 id uuid primary key default gen_random_uuid(),
 reference uuid not null, kind text not null check(kind in ('contract_confirmation','payment_receipt','withdrawal_acknowledgement')),
 recipient text not null, subject text not null, document_sha256 text not null,
 template_version text not null default 'artales-document-mail-v1' check(template_version='artales-document-mail-v1'),
 sender text not null default 'ARTales <notifications@artales.net>' check(sender='ARTales <notifications@artales.net>'),
 started_at timestamptz not null default clock_timestamp(), outcome text not null default 'started'
 check(outcome in ('started','provider_accepted','unknown','not_sent')),
 provider_id uuid unique, recorded_at timestamptz,
 unique(reference,kind),
 check ((outcome='provider_accepted')=(provider_id is not null)),
 check ((outcome='started')=(recorded_at is null))
);
create table artales_legal_private.transactional_mail_events (
 event_id text primary key, attempt_id uuid not null references artales_legal_private.transactional_mail_attempts(id),
 event_type text not null check(event_type in ('email.sent','email.delivered','email.delivery_delayed','email.bounced','email.failed','email.suppressed','email.complained')),
 event_at timestamptz not null, recorded_at timestamptz not null default clock_timestamp(), payload_sha256 text not null
);
create index transactional_mail_events_attempt_idx on artales_legal_private.transactional_mail_events(attempt_id);
create table artales_legal_private.transactional_mail_manual (
 reference uuid not null, kind text not null check(kind in ('contract_confirmation','payment_receipt','withdrawal_acknowledgement')),
 recipient text not null, subject text not null, document_sha256 text not null,
 sender text not null check(sender in ('info@artales.net','payments@artales.net','support@artales.net')),
 reserved_by uuid not null, reserved_at timestamptz not null default clock_timestamp(),
 sent_by uuid, sent_at timestamptz, external_reference text,
 primary key(reference,kind),
 check ((sent_at is null and sent_by is null and external_reference is null) or
        (sent_at is not null and sent_by is not null and external_reference is not null))
);
alter table artales_legal_private.transactional_mail_attempts enable row level security;
alter table artales_legal_private.transactional_mail_events enable row level security;
alter table artales_legal_private.transactional_mail_manual enable row level security;
revoke all on artales_legal_private.transactional_mail_attempts,artales_legal_private.transactional_mail_events,
 artales_legal_private.transactional_mail_manual from public,anon,authenticated,service_role;

-- The server owns the source reference (successful business RPC or admin).
-- No service-role caller supplies the destination, attachment or version.
create function public.artales_claim_document_mail(p_reference uuid,p_kind text) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare s artales_legal_private.transactional_mail_sources%rowtype; a artales_legal_private.transactional_mail_attempts%rowtype;
begin
 if p_reference is null or p_kind is null then return '{"claimed":false}'::jsonb;end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-document-mail:'||p_kind||':'||p_reference::text,0));
 select * into s from artales_legal_private.transactional_mail_sources where reference=p_reference and kind=p_kind;
 if not found or not artales_legal_private.transactional_mail_valid_address(s.recipient)
  or exists(select 1 from artales_legal_private.transactional_mail_manual where reference=p_reference and kind=p_kind)
 then return '{"claimed":false}'::jsonb;end if;
 insert into artales_legal_private.transactional_mail_attempts(reference,kind,recipient,subject,document_sha256)
 values(s.reference,s.kind,s.recipient,artales_legal_private.transactional_mail_subject(s.kind,s.locale,s.reference),s.sha256)
 on conflict(reference,kind) do nothing returning * into a;
 if not found then return '{"claimed":false}'::jsonb;end if;
 return to_jsonb(s)||jsonb_build_object('claimed',true,'attempt_id',a.id,'subject',a.subject,'started_at',a.started_at);
end $$;

create function public.artales_record_document_mail(p_attempt uuid,p_outcome text,p_provider uuid) returns boolean
language plpgsql security definer set search_path=pg_catalog as $$
begin
 if p_outcome not in ('provider_accepted','unknown','not_sent') or p_outcome is null
  or (p_outcome='provider_accepted')<>(p_provider is not null) then return false;end if;
 update artales_legal_private.transactional_mail_attempts set outcome=p_outcome,provider_id=p_provider,recorded_at=clock_timestamp()
 where id=p_attempt and outcome='started';
 if found then return true;end if;
 return exists(select 1 from artales_legal_private.transactional_mail_attempts where id=p_attempt
  and outcome=p_outcome and provider_id is not distinct from p_provider);
end $$;

-- The HTTP boundary validates the signed raw event and records only this
-- transport's exact provider/recipient/subject. Duplicate event IDs must agree.
create function public.artales_record_document_mail_event(p_event_id text,p_provider_message_id uuid,p_event_type text,
 p_event_at timestamptz,p_payload_sha256 text,p_from text,p_to text,p_subject text) returns boolean
language plpgsql security definer set search_path=pg_catalog as $$
declare a artales_legal_private.transactional_mail_attempts%rowtype;
begin
 if p_event_id is null or p_event_id !~ '^[A-Za-z0-9_-]{1,128}$' or p_payload_sha256 is null or p_payload_sha256 !~ '^[a-f0-9]{64}$'
 or p_event_at is null or not isfinite(p_event_at) or p_event_at>clock_timestamp()+interval '5 minutes'
 or p_event_type is null or p_event_type not in ('email.sent','email.delivered','email.delivery_delayed','email.bounced','email.failed','email.suppressed','email.complained')
 then return false;end if;
 select * into a from artales_legal_private.transactional_mail_attempts where provider_id=p_provider_message_id;
 if not found or (p_from is distinct from a.sender and p_from is distinct from 'notifications@artales.net')
  or lower(p_to) is distinct from lower(a.recipient) or p_subject is distinct from a.subject
  or p_event_at<a.started_at-interval '5 minutes' then return false;end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-document-mail:'||a.kind||':'||a.reference::text,0));
 insert into artales_legal_private.transactional_mail_events(event_id,attempt_id,event_type,event_at,payload_sha256)
 values(p_event_id,a.id,p_event_type,p_event_at,p_payload_sha256) on conflict(event_id) do nothing;
 return exists(select 1 from artales_legal_private.transactional_mail_events
 where event_id=p_event_id and attempt_id=a.id and event_type=p_event_type and event_at=p_event_at and payload_sha256=p_payload_sha256);
end $$;

-- Admin review is required ahead of a manual effect, not merely after it.
-- Unknown/started attempts never repeat automatically. Wait for the in-flight
-- window and explicitly check Resend before manual reservation. A delivered
-- event or still-accepted message blocks reservation.
create function public.artales_reserve_manual_document_mail(p_actor uuid,p_reference uuid,p_kind text,p_sender text,p_reviewed boolean) returns boolean
language plpgsql security definer set search_path=pg_catalog as $$
declare s artales_legal_private.transactional_mail_sources%rowtype; a artales_legal_private.transactional_mail_attempts%rowtype;
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active)
 or p_sender is null or p_sender not in ('info@artales.net','payments@artales.net','support@artales.net') or p_reviewed is distinct from true
 or p_reference is null or p_kind is null then return false;end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-document-mail:'||p_kind||':'||p_reference::text,0));
 select * into s from artales_legal_private.transactional_mail_sources where reference=p_reference and kind=p_kind;
 if not found or not artales_legal_private.transactional_mail_valid_address(s.recipient) then return false;end if;
 select * into a from artales_legal_private.transactional_mail_attempts where reference=p_reference and kind=p_kind;
 if found then
  if lower(a.recipient) is distinct from lower(s.recipient) or a.started_at>clock_timestamp()-interval '5 minutes'
   or exists(select 1 from artales_legal_private.transactional_mail_events where attempt_id=a.id and event_type in ('email.delivered','email.complained'))
   or (a.outcome='provider_accepted' and not exists(select 1 from artales_legal_private.transactional_mail_events where attempt_id=a.id and event_type in ('email.bounced','email.failed','email.suppressed')))
  then return false;end if;
 end if;
 insert into artales_legal_private.transactional_mail_manual(reference,kind,recipient,subject,document_sha256,sender,reserved_by)
 values(s.reference,s.kind,s.recipient,artales_legal_private.transactional_mail_subject(s.kind,s.locale,s.reference),s.sha256,p_sender,p_actor)
 on conflict(reference,kind) do nothing;
 return found;
end $$;

create function public.artales_confirm_manual_document_mail(p_actor uuid,p_reference uuid,p_kind text,p_external_ref text) returns boolean
language plpgsql security definer set search_path=pg_catalog as $$
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active)
 or p_external_ref is null or length(trim(p_external_ref)) not between 3 and 254 or p_external_ref ~ '[[:cntrl:]]' then return false;end if;
 update artales_legal_private.transactional_mail_manual set sent_by=p_actor,sent_at=clock_timestamp(),external_reference=trim(p_external_ref)
 where reference=p_reference and kind=p_kind and sent_at is null and reserved_by=p_actor;
 if found then return true;end if;
 return exists(select 1 from artales_legal_private.transactional_mail_manual where reference=p_reference and kind=p_kind
 and sent_by=p_actor and external_reference=trim(p_external_ref));
end $$;

create function public.artales_admin_document_mail(p_actor uuid,p_page integer,p_reference uuid default null,p_kind text default null)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog as $$
declare rows jsonb;
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active)
 or p_page is null or p_page not between 1 and 100000 or ((p_reference is null)<>(p_kind is null)) then return null;end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.issued_at desc,x.reference,x.kind),'[]'::jsonb) into rows from (
 select s.reference,s.kind,s.locale,s.issued_at,s.sha256,
 coalesce(m.recipient,a.recipient,s.recipient) as recipient,
 artales_legal_private.transactional_mail_subject(s.kind,s.locale,s.reference) as subject,
 case when p_reference is not null then s.content else null end as content,
 a.outcome,a.started_at,a.provider_id,a.recorded_at,
 coalesce((select jsonb_agg(jsonb_build_object('type',e.event_type,'at',e.event_at) order by e.event_at,e.event_id)
   from artales_legal_private.transactional_mail_events e where e.attempt_id=a.id),'[]'::jsonb) as events,
 m.sender as manual_sender,m.reserved_at,m.reserved_by,m.sent_at,m.sent_by,m.external_reference,
 (a.id is null and m.reference is null and artales_legal_private.transactional_mail_valid_address(s.recipient)) as can_attempt,
 (m.reference is null and artales_legal_private.transactional_mail_valid_address(s.recipient) and
  (a.id is null or (lower(a.recipient)=lower(s.recipient) and a.started_at<=statement_timestamp()-interval '5 minutes'
  and not exists(select 1 from artales_legal_private.transactional_mail_events where attempt_id=a.id and event_type in ('email.delivered','email.complained'))
  and (a.outcome<>'provider_accepted' or exists(select 1 from artales_legal_private.transactional_mail_events where attempt_id=a.id and event_type in ('email.bounced','email.failed','email.suppressed')))))) as can_reserve
 from artales_legal_private.transactional_mail_sources s
 left join artales_legal_private.transactional_mail_attempts a on a.reference=s.reference and a.kind=s.kind
 left join artales_legal_private.transactional_mail_manual m on m.reference=s.reference and m.kind=s.kind
 where (p_reference is null or (s.reference=p_reference and s.kind=p_kind))
 order by s.issued_at desc,s.reference,s.kind limit 26 offset (p_page-1)*25) x;
 return rows;
end $$;

revoke execute on function artales_legal_private.transactional_mail_subject(text,text,uuid),
 artales_legal_private.transactional_mail_valid_address(text),
 public.artales_claim_document_mail(uuid,text),public.artales_record_document_mail(uuid,text,uuid),
 public.artales_record_document_mail_event(text,uuid,text,timestamptz,text,text,text,text),
 public.artales_reserve_manual_document_mail(uuid,uuid,text,text,boolean),
 public.artales_confirm_manual_document_mail(uuid,uuid,text,text),public.artales_admin_document_mail(uuid,integer,uuid,text)
 from public,anon,authenticated,service_role;
grant execute on function public.artales_claim_document_mail(uuid,text),public.artales_record_document_mail(uuid,text,uuid),
 public.artales_record_document_mail_event(text,uuid,text,timestamptz,text,text,text,text),
 public.artales_reserve_manual_document_mail(uuid,uuid,text,text,boolean),public.artales_confirm_manual_document_mail(uuid,uuid,text,text),
 public.artales_admin_document_mail(uuid,integer,uuid,text) to service_role;
END;
$artales_transactional_mail_atomic$;
