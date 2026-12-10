-- C3a.5b.2 isolated candidate, loaded after C3a.5a tests. NOT a migration.
-- Explicitly authorized seller policy is a separate authority from a
-- customer's binding action. No actual policy is admitted by this file.
create table artales_legal_private.qr_seller_acceptance_policies (
 id text primary key check(id ~ '^[a-z0-9][a-z0-9-]{2,100}$'),
 merchant_version text not null references artales_legal_private.merchant_versions(id),
 terms_revision_id text not null references artales_legal_private.document_releases(revision_id),
 rights_revision_id text not null references artales_legal_private.document_releases(revision_id),
 mode text not null check(mode='accept_on_order_submission'),
 approval_ref text not null check(length(btrim(approval_ref)) between 8 and 200),
 effective_at timestamptz not null check(isfinite(effective_at)),
 admitted_at timestamptz not null default clock_timestamp(),
 cs_statement text not null check(cs_statement='ARTales přijímá vaši objednávku za potvrzených podmínek.'),
 en_statement text not null check(en_statement='ARTales accepts your order on the confirmed terms.'),
 unique(merchant_version,terms_revision_id,rights_revision_id)
);
alter table artales_legal_private.qr_seller_acceptance_policies enable row level security;
revoke all on artales_legal_private.qr_seller_acceptance_policies from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_seller_acceptance_policies to service_role;
create trigger artales_no_policy_rewrite before update or delete on artales_legal_private.qr_seller_acceptance_policies
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_policy_truncate before truncate on artales_legal_private.qr_seller_acceptance_policies
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

create function artales_legal_private.guard_qr_seller_policy() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Seller policy admission requires READ COMMITTED' using errcode='25000'; end if;
 -- Same release fence as the immutable legal catalog.
 perform pg_advisory_xact_lock(647128031);
 new.admitted_at:=clock_timestamp();
 if new.effective_at<new.admitted_at or not exists(
   select 1 from artales_legal_private.document_releases t
   join artales_legal_private.document_releases r on r.revision_id=new.rights_revision_id
   where t.revision_id=new.terms_revision_id and t.kind='terms' and r.kind='consumer_rights'
     and t.merchant_version=new.merchant_version and r.merchant_version=new.merchant_version
     and t.effective_at<=new.effective_at and r.effective_at<=new.effective_at)
 then raise exception 'Seller policy release scope or time invalid' using errcode='23514'; end if;
 return new;
end $$;
create trigger artales_guard_seller_policy before insert on artales_legal_private.qr_seller_acceptance_policies
 for each row execute function artales_legal_private.guard_qr_seller_policy();

-- Existing review functions now resolve no offer unless the currently
-- applicable paired releases have a separately authorized seller policy.
-- Adding the policy to the bundle binds it into the existing review digest;
-- previous prepared reviews without a policy become stale, never rewritten.
create or replace function artales_legal_private.current_qr_bundle(p_locale text,p_at timestamptz)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare t artales_legal_private.document_releases%rowtype;
 r artales_legal_private.document_releases%rowtype; seller jsonb;
 p artales_legal_private.qr_seller_acceptance_policies%rowtype;
begin
 if p_locale is null or p_locale not in ('cs','en') then return null; end if;
 select * into t from artales_legal_private.document_releases
  where kind='terms' and effective_at<=p_at order by effective_at desc limit 1;
 if not found then return null; end if;
 select * into r from artales_legal_private.document_releases
  where kind='consumer_rights' and effective_at<=p_at order by effective_at desc limit 1;
 if not found or r.merchant_version<>t.merchant_version then return null; end if;
 select * into p from artales_legal_private.qr_seller_acceptance_policies
 where merchant_version=t.merchant_version and terms_revision_id=t.revision_id
   and rights_revision_id=r.revision_id and effective_at<=p_at;
 if not found then return null; end if;
 select snapshot into strict seller from artales_legal_private.merchant_versions where id=t.merchant_version;
 return jsonb_build_object('merchant',seller,
   'seller_acceptance_policy',jsonb_build_object('id',p.id,'mode',p.mode,
     'statement',case p_locale when 'cs' then p.cs_statement else p.en_statement end),
   'terms',jsonb_build_object('id',t.revision_id||':'||p_locale,'sha256',case p_locale when 'cs' then t.cs_sha256 else t.en_sha256 end),
   'consumer_rights',jsonb_build_object('id',r.revision_id||':'||p_locale,'sha256',case p_locale when 'cs' then r.cs_sha256 else r.en_sha256 end));
end $$;


create table artales_legal_private.qr_seller_acceptances (
 id uuid primary key default gen_random_uuid(),
 confirmation_id uuid not null unique references artales_legal_private.qr_confirmations(id) on delete restrict,
 policy_id text not null references artales_legal_private.qr_seller_acceptance_policies(id) on delete restrict,
 accepted_at timestamptz not null,
 locale text not null check(locale in ('cs','en')),
 statement_text text not null check(length(btrim(statement_text))>0)
 -- Internal seller acceptance event only; no asserted communication,
 -- legal conclusion timestamp, receipt of money, supply or delivery.
);
alter table artales_legal_private.qr_seller_acceptances enable row level security;
revoke all on artales_legal_private.qr_seller_acceptances from public,anon,authenticated,service_role;
grant select,insert on artales_legal_private.qr_seller_acceptances to service_role;
create trigger artales_no_acceptance_rewrite before update or delete on artales_legal_private.qr_seller_acceptances
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_acceptance_truncate before truncate on artales_legal_private.qr_seller_acceptances
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

create function artales_legal_private.guard_qr_seller_acceptance() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare c artales_legal_private.qr_confirmations%rowtype;
 q artales_legal_private.qr_reviews%rowtype;
 p artales_legal_private.qr_seller_acceptance_policies%rowtype;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Seller acceptance requires READ COMMITTED' using errcode='25000'; end if;
 select * into strict c from artales_legal_private.qr_confirmations where id=new.confirmation_id;
 select * into strict q from artales_legal_private.qr_reviews where id=c.review_id;
 select * into strict p from artales_legal_private.qr_seller_acceptance_policies where id=new.policy_id;
 -- The confirmation guard already locks the account/order graph. Repeat the
 -- shared policy fence; reject old confirmations and any changed bundle.
 perform pg_advisory_xact_lock_shared(647128031);
 new.accepted_at:=clock_timestamp();
 if c.confirmed_at<transaction_timestamp() or new.accepted_at<c.confirmed_at
   or p.effective_at>c.confirmed_at
   or q.bundle->'seller_acceptance_policy'->>'id' is distinct from p.id
   or q.bundle->'seller_acceptance_policy'->>'mode' is distinct from p.mode
   or q.bundle is distinct from artales_legal_private.current_qr_bundle(q.locale,new.accepted_at)
   or not artales_legal_private.qr_order_matches_review(c.order_id,q.id)
   or not exists(select 1 from public.orders where id=c.order_id and status='pending_payment'
     and payment_status='pending' and paid_at is null and fulfilled_at is null and cancelled_at is null)
 then raise exception 'Seller acceptance requires current newly confirmed unpaid order and policy' using errcode='23514'; end if;
 new.locale:=q.locale;
 new.statement_text:=case q.locale when 'cs' then p.cs_statement else p.en_statement end;
 if new.statement_text is distinct from q.bundle->'seller_acceptance_policy'->>'statement'
 then raise exception 'Seller acceptance statement changed' using errcode='23514'; end if;
 return new;
end $$;
create trigger artales_guard_seller_acceptance before insert on artales_legal_private.qr_seller_acceptances
 for each row execute function artales_legal_private.guard_qr_seller_acceptance();

create function artales_legal_private.record_qr_seller_acceptance() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
declare policy text;
begin
 select bundle->'seller_acceptance_policy'->>'id' into policy
 from artales_legal_private.qr_reviews where id=new.review_id;
 if policy is null then raise exception 'Seller acceptance policy unavailable' using errcode='23514'; end if;
 insert into artales_legal_private.qr_seller_acceptances(confirmation_id,policy_id)
 values(new.id,policy);
 return new;
end $$;
create trigger artales_record_seller_acceptance after insert on artales_legal_private.qr_confirmations
 for each row execute function artales_legal_private.record_qr_seller_acceptance();

-- A direct confirmation insert cannot bypass the seller acceptance record.
create function artales_legal_private.require_qr_seller_acceptance() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if not exists(select 1 from artales_legal_private.qr_seller_acceptances where confirmation_id=new.id)
 then raise exception 'New QR confirmation requires seller acceptance' using errcode='23514'; end if;
 return null;
end $$;
create constraint trigger artales_qr_confirmation_requires_seller after insert on artales_legal_private.qr_confirmations
 deferrable initially deferred for each row execute function artales_legal_private.require_qr_seller_acceptance();

-- This fence is deliberately limited to reviewed QR orders. Existing
-- historical orders without review evidence keep their prior handling.
-- It is NOT a durable-communication or early-supply release gate yet.
create function artales_legal_private.guard_qr_payment_after_acceptance() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if (new.status in ('paid','fulfilled') or new.payment_status='paid' or
     new.provider_payment_id is not null or new.paid_at is not null or new.fulfilled_at is not null)
   and (new.status is distinct from old.status or new.payment_status is distinct from old.payment_status or
     new.provider_payment_id is distinct from old.provider_payment_id or new.paid_at is distinct from old.paid_at or
     new.fulfilled_at is distinct from old.fulfilled_at)
   and exists(select 1 from artales_legal_private.qr_confirmations c where c.order_id=new.id
     and not exists(select 1 from artales_legal_private.qr_seller_acceptances a where a.confirmation_id=c.id))
 then raise exception 'Reviewed QR payment requires seller acceptance' using errcode='23514'; end if;
 return new;
end $$;
create trigger artales_qr_payment_requires_seller before update of status,payment_status,provider_payment_id,paid_at,fulfilled_at
 on public.orders for each row execute function artales_legal_private.guard_qr_payment_after_acceptance();

-- Keep the existing acknowledgement RPC byte-for-byte unchanged. An own
-- acceptance read returns a distinct event and original order evidence.
create function public.artales_read_own_qr_seller_acceptance(p_user_id uuid,p_order_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare e jsonb; a artales_legal_private.qr_seller_acceptances%rowtype;
begin
 e:=public.artales_read_own_qr_contract_evidence(p_user_id,p_order_id);
 if e->>'ok' is distinct from 'true' then return e; end if;
 select s.* into a from artales_legal_private.qr_seller_acceptances s
 where s.confirmation_id=(e->>'evidence_id')::uuid;
 if not found then return jsonb_build_object('ok',false,'code','seller_acceptance_unavailable'); end if;
 return jsonb_build_object('ok',true,'code','seller_acceptance_recorded',
   'order_id',p_order_id,'acceptance_id',a.id,'policy_id',a.policy_id,
   'accepted_at',a.accepted_at,'locale',a.locale,'statement_text',a.statement_text,
   'order_evidence',e);
end $$;
revoke execute on function artales_legal_private.guard_qr_seller_policy(),
 artales_legal_private.guard_qr_seller_acceptance(),artales_legal_private.record_qr_seller_acceptance(),
 artales_legal_private.require_qr_seller_acceptance(),artales_legal_private.guard_qr_payment_after_acceptance()
 from public,anon,authenticated,service_role;
revoke execute on function public.artales_read_own_qr_seller_acceptance(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_own_qr_seller_acceptance(uuid,uuid) to service_role;
