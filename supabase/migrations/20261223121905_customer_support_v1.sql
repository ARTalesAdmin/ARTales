-- Additive manual customer care only. No economic mutation, email or automation.
-- Single atomic statement for the existing native CLI release path.
DO $customer_support_atomic$
BEGIN
set local lock_timeout = '5s';
if to_regclass('public.artales_inbox_messages') is null
 or to_regclass('public.artales_economic_correction_cases') is null
 or not exists(select 1 from supabase_migrations.schema_migrations where version='20261213131912')
then raise exception 'Customer care requires applied C4a'; end if;

create table public.artales_customer_cases (
 id uuid primary key,
 user_id uuid not null references public.profiles(id) on delete cascade,
 order_id uuid,
 category text not null check(category in ('payment','credit','refund','account','technical','content','other')),
 description text not null check(length(btrim(description)) between 1 and 2000),
 status text not null default 'open' check(status in ('open','waiting_customer','waiting_manual','waiting_feature','closed')),
 revision integer not null default 0 check(revision>=0),
 created_by uuid not null,
 created_at timestamptz not null default clock_timestamp(),
 updated_at timestamptz not null default clock_timestamp(),
 unique(id,user_id)
);
create index artales_customer_cases_user_idx on public.artales_customer_cases(user_id,updated_at desc,id);
create index artales_customer_cases_status_idx on public.artales_customer_cases(status,updated_at desc,id);
-- Same unresolved order/category has one tracking case, rather than a second economic case.
create unique index artales_customer_case_order_open_idx on public.artales_customer_cases(user_id,order_id,category)
 where order_id is not null and status<>'closed';

create table public.artales_customer_case_events (
 id uuid primary key,
 case_id uuid not null,
 user_id uuid not null,
 actor_id uuid not null,
 kind text not null check(kind in ('status','note','email','bank','refund','inbox')),
 note text not null check(length(btrim(note)) between 1 and 6000),
 external_ref text check(length(btrim(external_ref)) between 1 and 200),
 subject text check(length(btrim(subject)) between 1 and 200),
 message_id uuid,
 new_status text check(new_status in ('open','waiting_customer','waiting_manual','waiting_feature','closed')),
 amount_minor integer check(amount_minor>0),
 currency text check(currency in ('CZK','EUR')),
 occurred_on date,
 sender_alias text check(length(split_part(sender_alias,'@',1))<=64 and sender_alias ~ '^[a-z0-9_-]+([.][a-z0-9_-]+)*@artales[.]net$'),
 check((kind='email')=(sender_alias is not null)),
 created_at timestamptz not null default clock_timestamp(),
 foreign key(case_id,user_id) references public.artales_customer_cases(id,user_id) on delete cascade,
 foreign key(message_id,user_id) references public.artales_inbox_messages(id,user_id) on delete cascade,
 check((kind='inbox')=(message_id is not null)),
 check((kind='status')=(new_status is not null)),
 check((kind='inbox')=(subject is not null)),
 check((kind in ('email','bank','refund'))=(external_ref is not null)),
 check((kind in ('email','bank','refund'))=(occurred_on is not null)),
 check((kind='refund')=(amount_minor is not null and currency is not null)),
 check(kind='refund' or (amount_minor is null and currency is null))
);
create index artales_customer_case_event_idx on public.artales_customer_case_events(case_id,created_at desc,id);
create unique index artales_customer_case_email_ref_idx on public.artales_customer_case_events(user_id,lower(external_ref)) where kind='email';
create unique index artales_customer_case_refund_ref_idx on public.artales_customer_case_events(lower(external_ref)) where kind='refund';
create unique index artales_customer_case_bank_ref_idx on public.artales_customer_case_events(user_id,lower(external_ref)) where kind='bank';
alter table public.artales_customer_cases enable row level security;
alter table public.artales_customer_case_events enable row level security;
revoke all on public.artales_customer_cases,public.artales_customer_case_events from public,anon,authenticated,service_role;
grant select,insert,update(status,revision,updated_at) on public.artales_customer_cases to service_role;
grant select,insert on public.artales_customer_case_events to service_role;

-- Server-side service-role only; actor is obtained from requireAdmin, then rechecked here.
create function public.artales_create_customer_case(p_actor uuid,p_request uuid,p_user uuid,p_order uuid,p_category text,p_description text)
returns uuid language plpgsql security invoker set search_path=pg_catalog as $fn$
declare existing public.artales_customer_cases%rowtype;
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active is true) then
  raise exception 'admin_required';
 end if;
 if p_request is null or p_user is null or p_description is null or length(btrim(p_description)) not between 1 and 2000
  or p_category is null or p_category not in ('payment','credit','refund','account','technical','content','other')
  or not exists(select 1 from public.profiles where id=p_user)
  or (p_order is not null and not exists(select 1 from public.orders where id=p_order and user_id=p_user))
 then raise exception 'invalid_case'; end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-customer-case:'||p_user::text,0));
 select * into existing from public.artales_customer_cases where id=p_request;
 if found then
  if existing.user_id=p_user and existing.order_id is not distinct from p_order and existing.category=p_category
   and existing.description=btrim(p_description) and existing.created_by=p_actor then return existing.id; end if;
  raise exception 'request_conflict';
 end if;
 -- Across browser reloads, do not multiply identical unresolved requests or linked order cases.
 select * into existing from public.artales_customer_cases where user_id=p_user and status<>'closed' and category=p_category
   and order_id is not distinct from p_order and (p_order is not null or description=btrim(p_description))
 order by created_at,id limit 1;
 if found then
  if existing.description=btrim(p_description) then return existing.id; end if;
  raise exception 'order_case_exists';
 end if;
 insert into public.artales_customer_cases(id,user_id,order_id,category,description,created_by)
 values(p_request,p_user,p_order,p_category,btrim(p_description),p_actor);
 return p_request;
end;
$fn$;

create function public.artales_append_customer_case_event(
 p_actor uuid,p_request uuid,p_user uuid,p_case uuid,p_revision integer,p_kind text,p_note text,
 p_ref text,p_subject text,p_status text,p_amount integer,p_currency text,p_date date,p_attested boolean,p_sender text default null
) returns uuid language plpgsql security invoker set search_path=pg_catalog as $fn$
declare c public.artales_customer_cases%rowtype; e public.artales_customer_case_events%rowtype; message uuid; recipient_active boolean;
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active is true) then raise exception 'admin_required'; end if;
 if p_request is null or p_note is null or length(btrim(p_note)) not between 1 and 6000
  or p_kind is null or p_kind not in ('status','note','email','bank','refund','inbox')
  or p_attested is not true then raise exception 'invalid_event'; end if;
 if (p_kind='email') is distinct from (p_sender is not null) then raise exception 'invalid_sender'; end if;
 p_note:=btrim(p_note); p_ref:=nullif(btrim(p_ref),''); p_subject:=nullif(btrim(p_subject),'');
 perform pg_advisory_xact_lock(hashtextextended('artales-customer-case:'||p_user::text,0));
 select * into c from public.artales_customer_cases where id=p_case and user_id=p_user for update;
 if not found then raise exception 'case_not_found'; end if;
 select * into e from public.artales_customer_case_events where id=p_request;
 if found then
  if e.case_id=p_case and e.user_id=p_user and e.actor_id=p_actor and e.kind=p_kind and e.note=p_note
   and e.external_ref is not distinct from p_ref and e.subject is not distinct from p_subject
   and e.new_status is not distinct from p_status and e.amount_minor is not distinct from p_amount
   and e.sender_alias is not distinct from p_sender
   and e.currency is not distinct from p_currency and e.occurred_on is not distinct from p_date then return e.id; end if;
  raise exception 'request_conflict';
 end if;
 if p_revision is distinct from c.revision then raise exception 'stale_case'; end if;
 if c.status='closed' and (p_kind<>'status' or p_status is distinct from 'open') then raise exception 'case_closed'; end if;
 if p_kind='status' then
  if p_status is null or p_status=c.status then raise exception 'invalid_status'; end if;
  -- An unresolved canonical economic review cannot be presented as closed support.
  if p_status='closed' and exists(select 1 from public.artales_economic_correction_cases where order_id=c.order_id and outcome='review_required')
  then raise exception 'economic_review_pending'; end if;
 end if;
 if p_kind in ('email','bank','refund') and (p_date is null or p_date>current_date or p_ref is null)
 then raise exception 'external_evidence_required'; end if;
 if p_kind='inbox' then
  select is_active into recipient_active from public.profiles where id=p_user;
  if recipient_active is distinct from true or p_subject is null or length(p_note)>5900 then raise exception 'recipient_unavailable'; end if;
  -- Same text in the two required locale slots: this is a manually authored
  -- message in the chosen language, not an automatically translated template.
  select * into e from public.artales_customer_case_events where case_id=p_case and kind='inbox' and subject=p_subject and note=p_note limit 1;
  if found then return e.id; end if;
  insert into public.artales_inbox_messages(user_id,delivery_key,category,template_version,subject_cs,subject_en,body_cs,body_en)
  values(p_user,'customer-care:'||p_request::text,'support',1,p_subject,p_subject,p_note||E'\n\nID případu / Case ID: '||p_case::text,p_note||E'\n\nID případu / Case ID: '||p_case::text) returning id into message;
 end if;
 insert into public.artales_customer_case_events(id,case_id,user_id,actor_id,kind,note,external_ref,subject,message_id,new_status,amount_minor,currency,occurred_on,sender_alias)
 values(p_request,p_case,p_user,p_actor,p_kind,p_note,p_ref,p_subject,message,p_status,p_amount,p_currency,p_date,p_sender);
 update public.artales_customer_cases set revision=revision+1,updated_at=clock_timestamp(),status=coalesce(p_status,status) where id=p_case;
 return p_request;
end;
$fn$;

revoke all on function public.artales_create_customer_case(uuid,uuid,uuid,uuid,text,text),
 public.artales_append_customer_case_event(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,integer,text,date,boolean,text)
 from public,anon,authenticated,service_role;
grant execute on function public.artales_create_customer_case(uuid,uuid,uuid,uuid,text,text),
 public.artales_append_customer_case_event(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,integer,text,date,boolean,text)
 to service_role;
END;
$customer_support_atomic$;
