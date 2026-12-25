-- ARTales C3a.2: versioned QR contract review and atomic legal evidence.
-- One atomic statement, as required by the pinned native CLI 2.122.0.
-- No merchant/document admission, historical backfill, payment, or purchase activation.
DO $artales_c3_atomic$
BEGIN
set local lock_timeout = '5s';
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261213073118')
  or not exists(select 1 from supabase_migrations.schema_migrations where version='20261213113818')
  or not exists(select 1 from supabase_migrations.schema_migrations where version='20261213131912')
  or not exists(select 1 from supabase_migrations.schema_migrations where version='20261223121905')
  or not coalesce((select 'application_name=artales_c1_qr_rpc_scope'=any(proconfig) from pg_proc where oid='public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)'::regprocedure),false)
then raise exception 'C3 requires applied C1/C2, Inbox and customer care migrations'; end if;
lock table public.orders,public.order_items in share row exclusive mode;
create schema artales_legal_private;
revoke all on schema artales_legal_private from public,anon,authenticated,service_role;
grant usage on schema artales_legal_private to service_role;

create table artales_legal_private.merchant_versions (
 id text primary key check(id ~ '^[a-z0-9][a-z0-9-]{2,100}$'),
 snapshot jsonb not null check(jsonb_typeof(snapshot)='object'),
 admitted_at timestamptz not null default clock_timestamp(),
 check(coalesce(snapshot ?& array['id','brand','legalName','legalForm','registrationNumber','street','postalCode','city','countryCode','email','phone']
   and snapshot - array['id','brand','legalName','legalForm','registrationNumber','street','postalCode','city','countryCode','email','phone'] = '{}'::jsonb
   and snapshot->>'id'=id
   and snapshot->>'countryCode'='CZ'
   and snapshot->>'legalForm' in ('sole-trader','company')
   and jsonb_typeof(snapshot->'id')='string' and length(btrim(snapshot->>'id')) between 1 and 1000
   and jsonb_typeof(snapshot->'brand')='string' and length(btrim(snapshot->>'brand')) between 1 and 1000
   and jsonb_typeof(snapshot->'legalName')='string' and length(btrim(snapshot->>'legalName')) between 1 and 1000
   and jsonb_typeof(snapshot->'legalForm')='string' and length(btrim(snapshot->>'legalForm')) between 1 and 1000
   and jsonb_typeof(snapshot->'registrationNumber')='string' and length(btrim(snapshot->>'registrationNumber')) between 1 and 1000
   and jsonb_typeof(snapshot->'street')='string' and length(btrim(snapshot->>'street')) between 1 and 1000
   and jsonb_typeof(snapshot->'postalCode')='string' and length(btrim(snapshot->>'postalCode')) between 1 and 1000
   and jsonb_typeof(snapshot->'city')='string' and length(btrim(snapshot->>'city')) between 1 and 1000
   and jsonb_typeof(snapshot->'countryCode')='string' and length(btrim(snapshot->>'countryCode')) between 1 and 1000
   and jsonb_typeof(snapshot->'email')='string' and length(btrim(snapshot->>'email')) between 1 and 1000
   and jsonb_typeof(snapshot->'phone')='string' and length(btrim(snapshot->>'phone')) between 1 and 1000,false))
);
-- One row per paired document revision: an incomplete CS/EN release cannot
-- become applicable. Draft text is never admitted to this release-only table.
create table artales_legal_private.document_releases (
 revision_id text primary key check(revision_id ~ '^[a-z0-9][a-z0-9-]{2,100}$' and revision_id !~ '(^|-)draft(-|$)'),
 kind text not null check(kind in ('terms','consumer_rights')),
 merchant_version text not null references artales_legal_private.merchant_versions(id),
 previous_revision_id text references artales_legal_private.document_releases(revision_id),
 effective_at timestamptz not null check(isfinite(effective_at)),
 admitted_at timestamptz not null default clock_timestamp(),
 cs_content text not null check(length(btrim(cs_content))>0 and length(cs_content)<=250000),
 en_content text not null check(length(btrim(en_content))>0 and length(en_content)<=250000),
 cs_sha256 text not null check(cs_sha256=encode(sha256(convert_to(cs_content,'UTF8')),'hex')),
 en_sha256 text not null check(en_sha256=encode(sha256(convert_to(en_content,'UTF8')),'hex')),
 unique(kind,effective_at)
);
create function artales_legal_private.guard_release_admission() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare prior artales_legal_private.document_releases%rowtype;
begin
 -- Exclusive half of the document-release fence. Checkout takes a shared
 -- transaction advisory lock on this same reserved key, not a table SHARE
 -- lock (which would require unnecessary table write privileges).
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Legal document admission requires READ COMMITTED' using errcode='25000';
 end if;
 perform pg_advisory_xact_lock(647128031);
 new.admitted_at:=clock_timestamp();
 if new.effective_at<new.admitted_at then
   raise exception 'Legal document release cannot be backdated' using errcode='23514';
 end if;
 select * into prior from artales_legal_private.document_releases
 where kind=new.kind order by effective_at desc limit 1;
 if found then
   if new.previous_revision_id is distinct from prior.revision_id or new.effective_at<=prior.effective_at
     then raise exception 'Legal document predecessor mismatch' using errcode='23514'; end if;
 elsif new.previous_revision_id is not null then
   raise exception 'Legal document predecessor missing' using errcode='23514';
 end if;
 return new;
end $$;
create trigger artales_guard_release_admission before insert on artales_legal_private.document_releases
 for each row execute function artales_legal_private.guard_release_admission();

create function artales_legal_private.current_qr_bundle(p_locale text,p_at timestamptz)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare t artales_legal_private.document_releases%rowtype;
 r artales_legal_private.document_releases%rowtype; seller jsonb;
begin
 if p_locale is null or p_locale not in ('cs','en') then return null; end if;
 select * into t from artales_legal_private.document_releases
  where kind='terms' and effective_at<=p_at order by effective_at desc limit 1;
 if not found then return null; end if;
 select * into r from artales_legal_private.document_releases
  where kind='consumer_rights' and effective_at<=p_at order by effective_at desc limit 1;
 if not found or r.merchant_version<>t.merchant_version or r.effective_at<>t.effective_at then return null; end if;
 select snapshot into strict seller from artales_legal_private.merchant_versions where id=t.merchant_version;
 return jsonb_build_object('merchant',seller,
   'terms',jsonb_build_object('id',t.revision_id||':'||p_locale,'sha256',case p_locale when 'cs' then t.cs_sha256 else t.en_sha256 end),
   'consumer_rights',jsonb_build_object('id',r.revision_id||':'||p_locale,'sha256',case p_locale when 'cs' then r.cs_sha256 else r.en_sha256 end));
end $$;

-- Offer authority remains the existing authenticated server pricebook and FX
-- resolver. This boundary validates shape and equality, not independent FX.
-- No client may submit arbitrary offer JSON to the future service adapter.
create function artales_legal_private.valid_qr_offer(o jsonb) returns boolean
 language plpgsql immutable security invoker set search_path=pg_catalog as $$
declare amount int; base int; credits int;
begin
 if o is null or jsonb_typeof(o)<>'object' then return false; end if;
 if not (o ?& array['kind','package_code','country','rail','currency','amount_cents','base_eur_cents','credit_amount','title'])
   or (select count(*) from jsonb_object_keys(o))<>9
   or jsonb_typeof(o->'kind')<>'string' or jsonb_typeof(o->'package_code')<>'string'
   or jsonb_typeof(o->'country')<>'string' or jsonb_typeof(o->'rail')<>'string'
   or jsonb_typeof(o->'currency')<>'string' or jsonb_typeof(o->'title')<>'string'
   or jsonb_typeof(o->'amount_cents')<>'number' or jsonb_typeof(o->'base_eur_cents')<>'number'
   or o->>'amount_cents' !~ '^[1-9][0-9]{0,9}$' or o->>'base_eur_cents' !~ '^[1-9][0-9]{0,9}$'
   or o->>'package_code' !~ '^[a-z0-9_]{1,80}$' or o->>'country' !~ '^[A-Z]{2}$'
   or length(btrim(o->>'title')) not between 1 and 200 then return false; end if;
 amount:=(o->>'amount_cents')::int; base:=(o->>'base_eur_cents')::int;
 if o->>'kind'='credit_topup' then
   if jsonb_typeof(o->'credit_amount')<>'number' or o->>'credit_amount' !~ '^[1-9][0-9]{0,9}$' then return false; end if;
   credits:=(o->>'credit_amount')::int;
   if credits<=0 then return false; end if;
 elsif o->>'kind'='support' then
   if o->'credit_amount' is distinct from 'null'::jsonb then return false; end if;
 else return false;
 end if;
 if o->>'country'='CZ' then return o->>'rail'='cz_domestic_qr' and o->>'currency'='CZK'; end if;
 return o->>'rail'='sepa_qr' and o->>'currency'='EUR' and amount=base;
exception when numeric_value_out_of_range or invalid_text_representation then return false;
end $$;

create table artales_legal_private.qr_reviews (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null,
 request_key text not null check(request_key ~ '^[A-Za-z0-9_-]{8,120}$'),
 locale text not null check(locale in ('cs','en')),
 offer jsonb not null check(artales_legal_private.valid_qr_offer(offer)),
 bundle jsonb not null,
 terms_action_text text not null,
 binding_action_text text not null,
 prepared_at timestamptz not null,
 expires_at timestamptz not null,
 review_digest text not null check(review_digest ~ '^[a-f0-9]{64}$'),
 unique(user_id,request_key)
);
create table artales_legal_private.qr_confirmations (
 id uuid primary key default gen_random_uuid(),
 review_id uuid not null unique references artales_legal_private.qr_reviews(id),
 order_id uuid not null unique references public.orders(id) on delete restrict,
 confirmed_at timestamptz not null,
 terms_accepted boolean not null check(terms_accepted),
 binding_action_confirmed boolean not null check(binding_action_confirmed)
 -- No early-supply request or waiver, payment, seller acceptance, delivery,
 -- or privacy/analytics/marketing consent is inferred from this evidence.
);
alter table artales_legal_private.merchant_versions enable row level security;
alter table artales_legal_private.document_releases enable row level security;
alter table artales_legal_private.qr_reviews enable row level security;
alter table artales_legal_private.qr_confirmations enable row level security;
revoke all on all tables in schema artales_legal_private from public,anon,authenticated,service_role;
grant select on all tables in schema artales_legal_private to service_role;
grant insert on artales_legal_private.qr_reviews,artales_legal_private.qr_confirmations to service_role;

create function artales_legal_private.deny_legal_history_rewrite() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 raise exception 'Legal evidence is append-only' using errcode='23514';
end $$;
do $$ declare t text;
begin
 foreach t in array array['merchant_versions','document_releases','qr_reviews','qr_confirmations'] loop
   execute format('create trigger artales_legal_no_rewrite before update or delete on artales_legal_private.%I for each row execute function artales_legal_private.deny_legal_history_rewrite()',t);
   execute format('create trigger artales_legal_no_truncate before truncate on artales_legal_private.%I for each statement execute function artales_legal_private.deny_legal_history_rewrite()',t);
 end loop;
end $$;

create function artales_legal_private.guard_qr_review() returns trigger
 language plpgsql security invoker set search_path=pg_catalog set timezone='UTC' as $$
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Legal review requires READ COMMITTED' using errcode='25000'; end if;
 perform 1 from public.profiles where id=new.user_id and is_active and profile_completed_at is not null for update;
 if not found then raise exception 'Legal review account unavailable' using errcode='23514'; end if;
 perform pg_advisory_xact_lock_shared(647128031);
 new.prepared_at:=clock_timestamp();
 new.expires_at:=new.prepared_at+interval '30 minutes';
 new.bundle:=artales_legal_private.current_qr_bundle(new.locale,new.prepared_at);
 if new.bundle is null then raise exception 'No applicable legal document bundle' using errcode='23514'; end if;
 new.terms_action_text:=case new.locale when 'cs' then 'Souhlasím s uvedenými obchodními podmínkami.' else 'I agree to the stated terms of sale.' end;
 new.binding_action_text:=case new.locale when 'cs' then 'Objednávka zavazující k platbě' else 'Order with obligation to pay' end;
 new.review_digest:=encode(sha256(convert_to(jsonb_build_object('schema','qr-contract-review-v1',
   'review_id',new.id,'user_id',new.user_id,'request_key',new.request_key,'locale',new.locale,
   'offer',new.offer,'bundle',new.bundle,'prepared_at',new.prepared_at,
   'expires_at',new.expires_at,'terms_action_text',new.terms_action_text,
   'binding_action_text',new.binding_action_text,'early_supply','not_requested')::text,'UTF8')),'hex');
 return new;
end $$;
create trigger artales_guard_qr_review before insert on artales_legal_private.qr_reviews
 for each row execute function artales_legal_private.guard_qr_review();

create function artales_legal_private.qr_review_display(p_review_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select jsonb_build_object('review_id',q.id,'review_digest',q.review_digest,'locale',q.locale,
   'prepared_at',q.prepared_at,'expires_at',q.expires_at,'offer',q.offer,
   'merchant',q.bundle->'merchant','terms_action_text',q.terms_action_text,'binding_action_text',q.binding_action_text,
   'early_supply','not_requested',
   'terms',q.bundle->'terms'||jsonb_build_object('content',case q.locale when 'cs' then t.cs_content else t.en_content end),
   'consumer_rights',q.bundle->'consumer_rights'||jsonb_build_object('content',case q.locale when 'cs' then r.cs_content else r.en_content end))
 from artales_legal_private.qr_reviews q
 join artales_legal_private.document_releases t on t.revision_id||':'||q.locale=q.bundle->'terms'->>'id' and t.kind='terms'
 join artales_legal_private.document_releases r on r.revision_id||':'||q.locale=q.bundle->'consumer_rights'->>'id' and r.kind='consumer_rights'
 where q.id=p_review_id
$$;

create function artales_legal_private.qr_order_matches_review(p_order_id uuid,p_review_id uuid)
 returns boolean language sql stable security invoker set search_path=pg_catalog as $$
 select exists(select 1 from artales_legal_private.qr_reviews q join public.orders o
   on o.id=p_order_id and (o.user_id=q.user_id or (o.user_id is null and not exists(select 1 from public.profiles p where p.id=q.user_id))) where q.id=p_review_id
   and o.provider='manual_qr' and o.currency=q.offer->>'currency'
   and o.total_amount_cents=(q.offer->>'amount_cents')::int
   and o.subtotal_amount_cents=o.total_amount_cents and o.discount_amount_cents=0
   and o.metadata @> jsonb_build_object('checkout_method','manual_qr','idempotency_key',q.request_key,
     'checkout_kind',q.offer->>'kind','package_code',q.offer->>'package_code','billing_country',q.offer->>'country',
     'payment_rail',q.offer->>'rail','base_amount_eur_cents',q.offer->'base_eur_cents','credit_amount',q.offer->'credit_amount')
   and (select count(*) from public.order_items i where i.order_id=o.id)=1
   and exists(select 1 from public.order_items i where i.order_id=o.id
      and i.product_id is null and i.work_id is null and i.quantity=1
      and i.product_type=q.offer->>'kind' and i.title=q.offer->>'title'
      and i.currency=o.currency and i.unit_amount_cents=o.total_amount_cents and i.total_amount_cents=o.total_amount_cents
      and i.metadata @> jsonb_build_object('checkout_method','manual_qr','checkout_kind',q.offer->>'kind',
        'package_code',q.offer->>'package_code','billing_country',q.offer->>'country','payment_rail',q.offer->>'rail',
        'base_amount_eur_cents',q.offer->'base_eur_cents','credit_amount',q.offer->'credit_amount')))
$$;

create function artales_legal_private.guard_qr_confirmation() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_reviews%rowtype;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Legal confirmation requires READ COMMITTED' using errcode='25000'; end if;
 select * into strict q from artales_legal_private.qr_reviews where id=new.review_id;
 perform 1 from public.profiles where id=q.user_id and is_active and profile_completed_at is not null for update;
 if not found then raise exception 'Legal confirmation account unavailable' using errcode='23514'; end if;
 perform pg_advisory_xact_lock_shared(647128031);
 new.confirmed_at:=clock_timestamp();
 if q.prepared_at>=transaction_timestamp() or q.expires_at<=new.confirmed_at
   or q.bundle is distinct from artales_legal_private.current_qr_bundle(q.locale,new.confirmed_at)
   or new.terms_accepted is distinct from true or new.binding_action_confirmed is distinct from true then
   raise exception 'Legal confirmation review stale or not affirmative' using errcode='23514';
 end if;
 if not artales_legal_private.qr_order_matches_review(new.order_id,q.id)
   or not exists(select 1 from public.orders o where o.id=new.order_id and o.status='pending_payment'
     and o.payment_status='pending' and o.created_at>=transaction_timestamp() and o.created_at>=q.prepared_at
     and o.paid_at is null and o.fulfilled_at is null) then
   raise exception 'Legal confirmation requires matching newly created unpaid order' using errcode='23514';
 end if;
 return new;
end $$;
create trigger artales_guard_qr_confirmation before insert on artales_legal_private.qr_confirmations
 for each row execute function artales_legal_private.guard_qr_confirmation();

-- Existing orders remain unknown (no retrofit). Every newly inserted QR
-- order must have matching confirmation by commit. Later order/item changes
-- may advance lifecycle or correction status, never rewrite agreed terms.
create function artales_legal_private.require_qr_evidence() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare q uuid; o uuid;
begin
 if tg_table_name='orders' then
   -- Ordinary provider writes must not require private-schema permissions.
   if tg_op='INSERT' then
     if new.provider is distinct from 'manual_qr' then return null; end if;
   elsif new.provider is distinct from 'manual_qr' and old.provider is distinct from 'manual_qr' then
     return null;
   end if;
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
   if tg_op<>'INSERT' and exists(select 1 from public.orders where id=old.order_id and provider='manual_qr') then
     select review_id into q from artales_legal_private.qr_confirmations where order_id=old.order_id;
     if q is not null and not artales_legal_private.qr_order_matches_review(old.order_id,q) then
       raise exception 'Confirmed QR order items immutable' using errcode='23514'; end if;
   end if;
   if tg_op<>'DELETE' and exists(select 1 from public.orders where id=new.order_id and provider='manual_qr') then
     select review_id into q from artales_legal_private.qr_confirmations where order_id=new.order_id;
     if q is not null and not artales_legal_private.qr_order_matches_review(new.order_id,q) then
       raise exception 'Confirmed QR order items immutable' using errcode='23514'; end if;
   end if;
 end if;
 return null;
end $$;
create constraint trigger artales_qr_order_requires_evidence after insert or update on public.orders
 deferrable initially deferred for each row execute function artales_legal_private.require_qr_evidence();
create constraint trigger artales_qr_items_preserve_evidence after insert or update or delete on public.order_items
 deferrable initially deferred for each row execute function artales_legal_private.require_qr_evidence();

create function artales_legal_private.confirmed_qr_response(p_review_id uuid)
 returns jsonb language sql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
 select case when artales_legal_private.qr_order_matches_review(c.order_id,q.id) then
   jsonb_build_object('ok',true,'code','order_confirmed','review_id',q.id,'review_digest',q.review_digest,
     'order_id',c.order_id,'evidence_id',c.id,'confirmed_at',c.confirmed_at,'offer',q.offer,'locale',q.locale,'request_key',q.request_key)
 else jsonb_build_object('ok',false,'code','reconciliation_required') end
 from artales_legal_private.qr_reviews q join artales_legal_private.qr_confirmations c on c.review_id=q.id
 where q.id=p_review_id
$$;

create function public.artales_prepare_qr_contract_review(p_user_id uuid,p_request_key text,p_locale text,p_offer jsonb)
 returns jsonb language plpgsql security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_reviews%rowtype; b jsonb; now_at timestamptz; previous_order uuid;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Legal review requires READ COMMITTED' using errcode='25000'; end if;
 if p_user_id is null or p_request_key is null or p_request_key !~ '^[A-Za-z0-9_-]{8,120}$'
   or p_locale is null or p_locale not in ('cs','en') or not artales_legal_private.valid_qr_offer(p_offer)
   then return jsonb_build_object('ok',false,'code','invalid_review'); end if;
 perform 1 from public.profiles where id=p_user_id and is_active and profile_completed_at is not null for update;
 if not found then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
 perform pg_advisory_xact_lock_shared(647128031);
 now_at:=clock_timestamp();
 select * into q from artales_legal_private.qr_reviews where user_id=p_user_id and request_key=p_request_key;
 if found then
   select order_id into previous_order from artales_legal_private.qr_confirmations where review_id=q.id;
   if found then
     -- Recovery is not a new sale: price/locale may have changed since confirmation.
     if q.offer->>'kind' is distinct from p_offer->>'kind' or q.offer->>'package_code' is distinct from p_offer->>'package_code'
       or q.offer->>'country' is distinct from p_offer->>'country' then return jsonb_build_object('ok',false,'code','request_conflict'); end if;
     return artales_legal_private.confirmed_qr_response(q.id);
   end if;
   if q.locale<>p_locale or q.offer is distinct from p_offer then return jsonb_build_object('ok',false,'code','request_conflict'); end if;
   if q.expires_at<=now_at or q.bundle is distinct from artales_legal_private.current_qr_bundle(p_locale,now_at) then
     return jsonb_build_object('ok',false,'code','stale_review'); end if;
 else
   if exists(select 1 from public.orders where user_id=p_user_id and provider='manual_qr' and metadata->>'idempotency_key'=p_request_key)
     then return jsonb_build_object('ok',false,'code','historical_evidence_unavailable'); end if;
   b:=artales_legal_private.current_qr_bundle(p_locale,now_at);
   if b is null then return jsonb_build_object('ok',false,'code','documents_unavailable'); end if;
   insert into artales_legal_private.qr_reviews(user_id,request_key,locale,offer)
   values(p_user_id,p_request_key,p_locale,p_offer) returning * into q;
 end if;
 return jsonb_build_object('ok',true,'code','review_prepared','review',artales_legal_private.qr_review_display(q.id));
end $$;

create function public.artales_confirm_qr_contract_review(p_user_id uuid,p_review_id uuid,p_review_digest text,
 p_current_offer jsonb,p_terms_accepted boolean,p_binding_confirmed boolean)
 returns jsonb language plpgsql security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype; r jsonb; now_at timestamptz; oid uuid;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Legal confirmation requires READ COMMITTED' using errcode='25000'; end if;
 if p_user_id is null or p_review_id is null or p_review_digest is null or p_review_digest !~ '^[a-f0-9]{64}$'
   or p_terms_accepted is distinct from true or p_binding_confirmed is distinct from true
   or not artales_legal_private.valid_qr_offer(p_current_offer)
   then return jsonb_build_object('ok',false,'code','invalid_confirmation'); end if;
 perform 1 from public.profiles where id=p_user_id and is_active and profile_completed_at is not null for update;
 if not found then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
 select * into q from artales_legal_private.qr_reviews where id=p_review_id and user_id=p_user_id;
 if not found then return jsonb_build_object('ok',false,'code','review_unavailable'); end if;
 if q.review_digest is distinct from p_review_digest or q.offer is distinct from p_current_offer
   then return jsonb_build_object('ok',false,'code','stale_review'); end if;
 select * into c from artales_legal_private.qr_confirmations where review_id=q.id;
 if found then
   return artales_legal_private.confirmed_qr_response(q.id);
 end if;
 perform pg_advisory_xact_lock_shared(647128031);
 now_at:=clock_timestamp();
 if q.prepared_at>=transaction_timestamp() or q.expires_at<=now_at or q.bundle is distinct from artales_legal_private.current_qr_bundle(q.locale,now_at)
   then return jsonb_build_object('ok',false,'code','stale_review'); end if;
 if exists(select 1 from public.orders where user_id=p_user_id and provider='manual_qr' and metadata->>'idempotency_key'=q.request_key)
   then return jsonb_build_object('ok',false,'code','historical_evidence_unavailable'); end if;
 r:=public.artales_create_manual_qr_order(p_user_id,q.request_key,q.offer->>'kind',q.offer->>'package_code',
   q.offer->>'country',q.offer->>'rail',q.offer->>'currency',(q.offer->>'amount_cents')::int,
   (q.offer->>'base_eur_cents')::int,(q.offer->>'credit_amount')::int,q.offer->>'title');
 if r->>'code' is distinct from 'order_created' then return r; end if;
 if r->>'reused' is distinct from 'false' then raise exception 'Legal confirmation cannot retrofit an order' using errcode='23514'; end if;
 oid:=(r->>'order_id')::uuid;
 insert into artales_legal_private.qr_confirmations(review_id,order_id,terms_accepted,binding_action_confirmed)
   values(q.id,oid,true,true) returning * into c;
 return artales_legal_private.confirmed_qr_response(q.id);
end $$;

create function public.artales_read_own_qr_contract_evidence(p_user_id uuid,p_order_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare c artales_legal_private.qr_confirmations%rowtype;
begin
 if not exists(select 1 from public.profiles p join public.orders o on o.user_id=p.id
   where p.id=p_user_id and p.is_active and p.profile_completed_at is not null and o.id=p_order_id and o.provider='manual_qr') then
   return jsonb_build_object('ok',false,'code','order_not_found');
 end if;
 select * into c from artales_legal_private.qr_confirmations where order_id=p_order_id;
 if not found then return jsonb_build_object('ok',false,'code','historical_evidence_unavailable'); end if;
 if not exists(select 1 from artales_legal_private.qr_reviews where id=c.review_id and user_id=p_user_id) then
   return jsonb_build_object('ok',false,'code','order_not_found'); end if;
 if not artales_legal_private.qr_order_matches_review(c.order_id,c.review_id) then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
 return jsonb_build_object('ok',true,'code','order_confirmation_recorded','order_id',c.order_id,'evidence_id',c.id,
   'confirmed_at',c.confirmed_at,'terms_accepted',c.terms_accepted,'binding_action_confirmed',c.binding_action_confirmed,
   'review',artales_legal_private.qr_review_display(c.review_id));
end $$;
create function public.artales_read_own_qr_contract_review(p_user_id uuid,p_review_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare q artales_legal_private.qr_reviews%rowtype;
 c artales_legal_private.qr_confirmations%rowtype; at_time timestamptz:=statement_timestamp();
begin
 select qr.* into q from artales_legal_private.qr_reviews qr join public.profiles p
 on p.id=qr.user_id and p.is_active and p.profile_completed_at is not null
 where qr.id=p_review_id and qr.user_id=p_user_id;
 if not found then return jsonb_build_object('ok',false,'code','review_unavailable'); end if;
 select * into c from artales_legal_private.qr_confirmations where review_id=q.id;
 if found then
   return artales_legal_private.confirmed_qr_response(q.id);
 end if;
 if q.expires_at<=at_time or q.bundle is distinct from artales_legal_private.current_qr_bundle(q.locale,at_time)
   then return jsonb_build_object('ok',false,'code','stale_review'); end if;
 return jsonb_build_object('ok',true,'code','review_prepared','review',artales_legal_private.qr_review_display(q.id));
end $$;

revoke execute on all functions in schema artales_legal_private from public,anon,authenticated,service_role;
grant execute on function artales_legal_private.current_qr_bundle(text,timestamptz),
 artales_legal_private.valid_qr_offer(jsonb),artales_legal_private.qr_review_display(uuid),
 artales_legal_private.qr_order_matches_review(uuid,uuid),
 artales_legal_private.confirmed_qr_response(uuid) to service_role;
revoke execute on function public.artales_prepare_qr_contract_review(uuid,text,text,jsonb),
 public.artales_confirm_qr_contract_review(uuid,uuid,text,jsonb,boolean,boolean),
 public.artales_read_own_qr_contract_evidence(uuid,uuid),
 public.artales_read_own_qr_contract_review(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_prepare_qr_contract_review(uuid,text,text,jsonb),
 public.artales_confirm_qr_contract_review(uuid,uuid,text,jsonb,boolean,boolean),
 public.artales_read_own_qr_contract_evidence(uuid,uuid),
 public.artales_read_own_qr_contract_review(uuid,uuid) to service_role;
END;
$artales_c3_atomic$;
