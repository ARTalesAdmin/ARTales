-- C2d.2 isolated PG17 candidate, not a production migration. Requires C2d.1.
lock table public.profiles in exclusive mode;
lock table public.orders,public.reader_credit_ledger,public.artales_economic_correction_cases,
  public.artales_economic_correction_resolutions in share row exclusive mode;

alter table public.artales_economic_correction_resolutions
  drop constraint artales_economic_correction_resolutions_decision_check,
  add column replacement_payment_id text,
  add column replacement_amount_minor integer,
  add column replacement_currency text,
  add column reversal_id uuid unique,
  add column reversed_at_credit bigint,
  add column unsettled_at_credit bigint;
-- Existing dismissals keep their actual recorded fields; no backfilled claims.
alter table public.artales_economic_correction_resolutions add constraint artales_correction_resolution_shape check(
  (decision='dismissed_after_review' and replacement_payment_id is null and replacement_amount_minor is null
    and replacement_currency is null and reversal_id is null and reversed_at_credit is null and unsettled_at_credit is null)
  or (decision='replacement_verified' and replacement_payment_id is not null
    and replacement_payment_id ~ '^manual_qr_sha256:[0-9a-f]{64}$'
    and replacement_amount_minor is not null and replacement_amount_minor>0
    and replacement_currency is not null and replacement_currency in ('EUR','CZK')
    and reversal_id is null and reversed_at_credit is null and unsettled_at_credit is null)
  or (decision='remaining_reversed' and replacement_payment_id is null and replacement_amount_minor is null
    and replacement_currency is null and reversal_id is not null
    and reversed_at_credit is not null and reversed_at_credit>0
    and unsettled_at_credit is not null and unsettled_at_credit>=0 and held_at_released=0)
);

-- A unique reservation across ORIGINAL and REPLACEMENT provider identities.
-- The digest is an identity fence, not proof of receipt or another cash ledger.
-- Existing identifiers are reserved exactly as recorded, without inventing any.
create table artales_economic_private.payment_identity_registry (
  provider text not null,
  fingerprint text not null,
  order_id uuid not null,
  resolution_id uuid,
  constraint artales_payment_identity_registry_pkey primary key(provider,fingerprint)
);
alter table artales_economic_private.payment_identity_registry enable row level security;
revoke all on artales_economic_private.payment_identity_registry from public,anon,authenticated,service_role;
grant select on artales_economic_private.payment_identity_registry to service_role;
insert into artales_economic_private.payment_identity_registry(provider,fingerprint,order_id)
  select provider,encode(sha256(convert_to(provider_payment_id,'UTF8')),'hex'),id from public.orders
  where provider is not null and provider_payment_id is not null;

-- Narrow non-callable evidence writer, same pattern as allocation trigger.
-- Both reservation paths use a real unique index, including cross-wallet races.
create function artales_economic_private.reserve_payment_identity()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
declare v_provider text; v_payment text; v_order uuid; v_resolution uuid;
begin
  if tg_table_name='orders' then
    if tg_op='UPDATE' then
      if old.provider_payment_id is not null and (new.provider_payment_id is distinct from old.provider_payment_id
         or new.provider is distinct from old.provider) then
        raise exception 'Recorded payment identity is immutable' using errcode='23514';
      end if;
      if row(new.provider,new.provider_payment_id) is not distinct from row(old.provider,old.provider_payment_id) then return new; end if;
    end if;
    if new.provider_payment_id is null then return new; end if;
    v_provider:=new.provider; v_payment:=new.provider_payment_id; v_order:=new.id;
  else
    if new.decision<>'replacement_verified' then return new; end if;
    v_provider:='manual_qr'; v_payment:=new.replacement_payment_id; v_resolution:=new.id;
    select order_id into strict v_order from public.artales_economic_correction_cases where id=new.case_id;
  end if;
  if v_provider is null or v_payment is null then raise exception 'Incomplete payment identity' using errcode='23514'; end if;
  insert into artales_economic_private.payment_identity_registry(provider,fingerprint,order_id,resolution_id)
    values(v_provider,encode(sha256(convert_to(v_payment,'UTF8')),'hex'),v_order,v_resolution);
  return new;
end;
$$;
revoke execute on function artales_economic_private.reserve_payment_identity() from public,anon,authenticated,service_role;
create trigger artales_reserve_original_payment after insert or update of provider,provider_payment_id on public.orders
for each row execute function artales_economic_private.reserve_payment_identity();
create trigger artales_reserve_replacement_payment after insert on public.artales_economic_correction_resolutions
for each row execute function artales_economic_private.reserve_payment_identity();

create or replace function public.artales_fulfill_verified_payment(
  p_order_id uuid, p_provider text, p_payment_id text,
  p_amount_cents integer, p_currency text, p_actor_id uuid
)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c1_qr_rpc_scope'
as $$
declare
  v_user_id uuid;
  v_order public.orders%rowtype;
  v_item public.order_items%rowtype;
  v_kind text;
  v_credit_text text;
  v_credit integer;
  v_emission_id uuid;
  v_now timestamptz;
  v_result jsonb;
  v_constraint text;
begin
  if p_order_id is null or p_actor_id is null
    or p_provider is null or p_provider='' or p_provider<>btrim(p_provider)
    or p_payment_id is null or length(p_payment_id) not between 1 and 200
    or p_payment_id<>btrim(p_payment_id)
    or p_amount_cents is null or p_amount_cents<=0
    or p_currency is null or p_currency !~ '^[A-Z]{3}$' then
    return jsonb_build_object('ok',false,'code','invalid_payment_evidence');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;

  -- Only an authorized, active administrator may attest a payment in C1a.
  -- No automatic provider/webhook authority is granted by this candidate.
  if not exists(select 1 from public.profiles
      where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select user_id into v_user_id from public.orders where id=p_order_id;
  if not found or v_user_id is null then
    return jsonb_build_object('ok',false,'code','order_not_found');
  end if;
  -- Same account-row serialization as existing membership and debit RPCs.
  -- Sorted actor/account locks avoid cross-account lock inversions.
  perform 1 from public.profiles where id in (v_user_id,p_actor_id) order by id for update;
  if not exists(select 1 from public.profiles
      where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if not exists(select 1 from public.profiles where id=v_user_id and is_active) then
    return jsonb_build_object('ok',false,'code','invalid_account');
  end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or v_order.user_id is distinct from v_user_id then
    return jsonb_build_object('ok',false,'code','order_changed');
  end if;
  if v_order.provider is distinct from p_provider
    or v_order.total_amount_cents is distinct from p_amount_cents
    or v_order.currency is distinct from p_currency then
    return jsonb_build_object('ok',false,'code','payment_terms_mismatch');
  end if;
  if v_order.provider_payment_id is not null
    and v_order.provider_payment_id is distinct from p_payment_id then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  end if;
  if exists(select 1 from public.orders
      where provider=p_provider and provider_payment_id=p_payment_id and id<>p_order_id) then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  end if;
  if v_order.status='fulfilled' and v_order.payment_status='paid'
    and v_order.provider_payment_id=p_payment_id
    and v_order.metadata ? 'economic_fulfillment_v1' then
    v_result:=v_order.metadata->'economic_fulfillment_v1';
    if v_result->>'ok'='true' and v_result->>'order_id'=p_order_id::text then
      return v_result;
    end if;
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if v_order.status='fulfilled' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if v_order.metadata ? 'economic_correction_case_id' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if not ((v_order.status='pending_payment' and v_order.payment_status='pending')
       or (v_order.status='paid' and v_order.payment_status='paid'))
    or v_order.fulfilled_at is not null or v_order.cancelled_at is not null
    or v_order.metadata ? 'economic_fulfillment_v1' then
    return jsonb_build_object('ok',false,'code','invalid_order_state');
  end if;

  -- This increment supports the existing single-item top-up/support offers only.
  perform 1 from public.order_items where order_id=p_order_id for update;
  if (select count(*) from public.order_items where order_id=p_order_id)<>1 then
    return jsonb_build_object('ok',false,'code','invalid_order_items');
  end if;
  select * into strict v_item from public.order_items where order_id=p_order_id;
  v_kind:=v_order.metadata->>'checkout_kind';
  if v_kind is null or v_kind not in ('credit_topup','support')
    or v_item.product_type is distinct from v_kind
    or v_item.metadata->>'checkout_kind' is distinct from v_kind
    or v_item.quantity<>1
    or v_item.unit_amount_cents is distinct from p_amount_cents
    or v_item.total_amount_cents is distinct from p_amount_cents
    or v_item.currency is distinct from p_currency
    or v_order.subtotal_amount_cents is distinct from p_amount_cents
    or v_order.discount_amount_cents<>0
    or v_item.fulfillment_status not in ('manual_required','not_ready','pending')
    or v_item.entitlement_type is not null
    or v_item.product_id is not null or v_item.work_id is not null then
    return jsonb_build_object('ok',false,'code','invalid_order_terms');
  end if;
  if exists(select 1 from public.reader_credit_ledger
    where credit_type='at_credit' and source='purchase'
      and metadata->>'order_id'=p_order_id::text) then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  v_credit_text:=v_order.metadata->>'credit_amount';
  if v_kind='credit_topup' then
    if v_credit_text is null or v_credit_text !~ '^[1-9][0-9]{0,9}$'
      or jsonb_typeof(v_order.metadata->'credit_amount') is distinct from 'number'
      or v_item.metadata->'credit_amount' is distinct from v_order.metadata->'credit_amount' then
      return jsonb_build_object('ok',false,'code','invalid_credit_terms');
    end if;
    if v_credit_text::bigint>2147483647 then
      return jsonb_build_object('ok',false,'code','invalid_credit_terms');
    end if;
    v_credit:=v_credit_text::integer;
  elsif v_credit_text is not null or v_item.metadata->>'credit_amount' is not null then
    return jsonb_build_object('ok',false,'code','invalid_credit_terms');
  end if;

  v_now:=clock_timestamp();
  if v_kind='credit_topup' then
    insert into public.reader_credit_ledger(user_id,credit_type,amount,source,note,metadata)
    values(v_user_id,'at_credit',v_credit,'purchase','Verified payment AT issuance',
      jsonb_build_object('order_id',p_order_id,'payment_method',p_provider,
        'emission_version',1,'emission_kind','purchase',
        'fulfilled_by_user_id',p_actor_id,'fulfilled_at',v_now))
    returning id into v_emission_id;
  end if;
  v_result:=jsonb_build_object('ok',true,'code','fulfilled','order_id',p_order_id,
    'emission_id',v_emission_id,'issued_at_credit',coalesce(v_credit,0));
  update public.order_items set fulfillment_status='fulfilled',updated_at=v_now where id=v_item.id;
  update public.orders set provider_payment_id=p_payment_id,status='fulfilled',payment_status='paid',
    paid_at=coalesce(paid_at,v_now),fulfilled_at=v_now,updated_at=v_now,
    metadata=metadata||jsonb_build_object('economic_fulfillment_v1',v_result,
      'payment_verified_at',v_now,'payment_verified_by_user_id',p_actor_id,
      'economic_payment_v1',jsonb_build_object('order_id',p_order_id,'provider',p_provider,
        'amount_minor',p_amount_cents,'currency',p_currency,'verification_method','admin_attestation',
        'received_at',null,'seller_context','unclassified','environment','unclassified'))
    where id=p_order_id;
  return v_result;
exception when unique_violation then
  get stacked diagnostics v_constraint=constraint_name;
  -- PL/pgSQL exception subtransaction rolls back all writes before returning.
  if v_constraint in ('artales_verified_provider_payment_uidx','artales_payment_identity_registry_pkey') then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  elsif v_constraint='artales_order_at_issuance_uidx' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  raise;
end;
$$;

create or replace function public.artales_guard_correction_resolution()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  o public.orders%rowtype;
  e public.reader_credit_ledger%rowtype;
  v_user_id uuid;
  v_expected bigint;
begin
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Correction resolution requires READ COMMITTED' using errcode='25000';
  end if;
  select * into c from public.artales_economic_correction_cases where id=new.case_id;
  if not found or c.outcome<>'review_required' or c.reason='customer_withdrawal' or c.emission_id is null then
    raise exception 'Case not eligible for resolution' using errcode='23514';
  end if;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if not found or v_user_id is null then raise exception 'Correction order missing' using errcode='23514'; end if;
  perform 1 from public.profiles where id in (new.actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=new.actor_id and is_active and role::text='admin') then
    raise exception 'Invalid correction reviewer' using errcode='23514';
  end if;
  select * into o from public.orders where id=c.order_id for update;
  if not found or o.user_id is distinct from v_user_id or o.status<>'fulfilled' or o.payment_status<>'paid'
    or o.fulfilled_at is null or nullif(o.provider_payment_id,'') is null
    or o.metadata->>'economic_correction_case_id' is distinct from c.id::text
    or o.metadata->>'checkout_kind' is distinct from 'credit_topup'
    or not coalesce(o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,'provider',o.provider,
      'amount_minor',o.total_amount_cents,'currency',o.currency,'verification_method','admin_attestation'),false) then
    raise exception 'Original payment requires reconciliation' using errcode='23514';
  end if;
  select * into e from public.reader_credit_ledger where id=c.emission_id;
  if not found or e.user_id is distinct from v_user_id or e.credit_type<>'at_credit' or e.source<>'purchase'
    or e.amount<=0 or e.metadata->>'emission_kind' is distinct from 'purchase'
    or e.metadata->>'order_id' is distinct from o.id::text
    or not coalesce(o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id,
      'emission_id',e.id,'issued_at_credit',e.amount),false) then
    raise exception 'Original emission requires reconciliation' using errcode='23514';
  end if;
  v_expected:=artales_economic_private.emission_remaining(e.id,v_user_id);
  if v_expected is null or v_expected<0 or v_expected>e.amount
    or not artales_economic_private.at_emission_is_held(e.id,v_user_id) then
    raise exception 'Disputed emission requires reconciliation' using errcode='23514';
  end if;
  if new.decision='dismissed_after_review' then
    if new.held_at_released is distinct from v_expected then
      raise exception 'Invalid dismissed hold quantity' using errcode='23514';
    end if;
  elsif new.decision='replacement_verified' then
    if c.reason<>'payment_failure' or o.provider<>'manual_qr'
      or new.replacement_amount_minor is distinct from o.total_amount_cents
      or new.replacement_currency is distinct from o.currency
      or new.replacement_payment_id is not distinct from o.provider_payment_id
      or new.held_at_released is distinct from v_expected then
      raise exception 'Replacement payment terms mismatch' using errcode='23514';
    end if;
  elsif new.decision='remaining_reversed' then
    if v_expected<=0 or new.reversed_at_credit is distinct from v_expected
      or new.unsettled_at_credit is distinct from e.amount::bigint-v_expected
      or new.held_at_released<>0 then
      raise exception 'Remaining reversal quantity mismatch' using errcode='23514';
    end if;
  else
    raise exception 'Unsupported correction decision' using errcode='23514';
  end if;
  return new;
end;
$$;

create or replace function public.artales_guard_customer_credit_debit()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_balance numeric;
begin
  if new.source in ('credit_spend','contribution') and (new.credit_type<>'at_credit' or new.amount>=0) then
    raise exception 'Invalid customer credit debit' using errcode='23514';
  end if;
  if new.credit_type<>'at_credit' then return new; end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic debit requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id=new.user_id
    and (new.source not in ('credit_spend','contribution') or is_active) for update;
  if not found then raise exception 'Inactive account for credit debit' using errcode='23514'; end if;
  if new.amount<0 then
    select coalesce(sum(amount::numeric),0) into v_balance from public.reader_credit_ledger
      where user_id=new.user_id and credit_type='at_credit';
    if new.source in ('credit_spend','contribution') then
      v_balance:=v_balance-artales_economic_private.at_held_total(new.user_id);
    end if;
    if v_balance < -(new.amount::numeric) then
      if new.source in ('credit_spend','contribution') then
        raise exception 'Insufficient balance for customer debit' using errcode='23514';
      end if;
      raise exception 'Insufficient balance for AT correction' using errcode='23514';
    end if;
    if new.source='admin_adjustment' then
      if not exists(
        select 1 from public.artales_economic_correction_cases c
        join public.reader_credit_ledger e on e.id=c.emission_id
        where c.id::text=new.metadata->>'correction_case_id'
          and c.outcome='internal_corrected' and c.reversal_id=new.id
          and c.order_id::text=new.metadata->>'order_id'
          and c.emission_id::text=new.metadata->>'reversed_emission_id'
          and e.user_id=new.user_id and e.credit_type='at_credit' and e.source='purchase'
          and e.amount=c.reversed_at_credit and e.amount::numeric=-(new.amount::numeric)
          and e.metadata->>'order_id'=c.order_id::text
      ) and not exists(
        select 1 from public.artales_economic_correction_resolutions r
        join public.artales_economic_correction_cases c on c.id=r.case_id
        join public.reader_credit_ledger e on e.id=c.emission_id
        where c.id::text=new.metadata->>'correction_case_id'
          and c.outcome='review_required' and r.decision='remaining_reversed'
          and r.reversal_id=new.id and c.order_id::text=new.metadata->>'order_id'
          and c.emission_id::text=new.metadata->>'reversed_emission_id'
          and r.id::text=new.metadata->>'correction_resolution_id'
          and e.user_id=new.user_id and e.credit_type='at_credit' and e.source='purchase'
          and e.metadata->>'order_id'=c.order_id::text
          and r.reversed_at_credit=-(new.amount::bigint)
          and e.amount::bigint=r.reversed_at_credit+r.unsettled_at_credit
      ) then raise exception 'AT correction requires original emission case' using errcode='23514'; end if;
    elsif new.source not in ('credit_spend','contribution') then
      raise exception 'Unrecognized negative AT operation' using errcode='23514';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.artales_dismiss_economic_correction(p_case_id uuid,p_actor_id uuid,p_review_reference text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  v_user_id uuid;
  v_remaining bigint;
begin
  if p_case_id is null or p_actor_id is null or p_review_reference is null
    or p_review_reference !~ '^[A-Za-z0-9._:-]{8,100}$' then
    return jsonb_build_object('ok',false,'code','invalid_resolution_reference');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Correction resolution requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into c from public.artales_economic_correction_cases where id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','case_not_found'); end if;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=p_case_id;
  if found then
    if r.decision<>'dismissed_after_review' or r.actor_id is distinct from p_actor_id or r.review_reference is distinct from p_review_reference then
      return jsonb_build_object('ok',false,'code','resolution_conflict');
    end if;
  else
    if c.outcome<>'review_required' or c.reason='customer_withdrawal' or c.emission_id is null
      or not artales_economic_private.at_emission_is_held(c.emission_id,v_user_id) then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    v_remaining:=artales_economic_private.emission_remaining(c.emission_id,v_user_id);
    if v_remaining is null or v_remaining<0 then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
    insert into public.artales_economic_correction_resolutions(case_id,actor_id,decision,review_reference,held_at_released)
      values(c.id,p_actor_id,'dismissed_after_review',p_review_reference,v_remaining) returning * into r;
  end if;
  return jsonb_build_object('ok',true,'code',r.decision,'case_id',r.case_id,'resolution_id',r.id,
    'held_at_released',r.held_at_released,'external_refund','not_performed');
end;
$$;

-- Exact compensating debit must exist at commit. A fabricated resolution or
-- failed reversal must never silently release a disputed emission.
create function artales_economic_private.verify_remaining_reversal()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if new.decision<>'remaining_reversed' then return null; end if;
  if not exists(
    select 1 from public.artales_economic_correction_cases c
    join public.reader_credit_ledger d on d.id=new.reversal_id
    join public.reader_credit_ledger e on e.id=c.emission_id
    join artales_economic_private.at_allocations a on a.debit_id=d.id and a.emission_id=e.id
    where c.id=new.case_id and e.user_id=d.user_id and d.source='admin_adjustment' and d.credit_type='at_credit'
      and d.amount::bigint=-new.reversed_at_credit and a.quantity=new.reversed_at_credit
      and d.metadata->>'correction_resolution_id'=new.id::text
      and d.metadata->>'correction_case_id'=c.id::text
      and artales_economic_private.emission_remaining(e.id,e.user_id)=0
  ) then raise exception 'Resolution lacks exact compensating debit' using errcode='23514'; end if;
  return null;
end;
$$;
revoke execute on function artales_economic_private.verify_remaining_reversal() from public,anon,authenticated,service_role;
create constraint trigger artales_remaining_reversal_integrity after insert on public.artales_economic_correction_resolutions
deferrable initially deferred for each row execute function artales_economic_private.verify_remaining_reversal();

-- Only explicit reviewed decisions, with immutable references. A replacement
-- must match the captured order price/currency, never the current pricebook.
-- A reviewed reversal consumes ONLY remaining disputed units. Prior
-- consumption is an unresolved amount, not a debt or a closed case.
create function public.artales_settle_economic_correction(
  p_case_id uuid,p_actor_id uuid,p_decision text,p_review_reference text,
  p_payment_id text,p_amount_minor integer,p_currency text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  o public.orders%rowtype;
  e public.reader_credit_ledger%rowtype;
  v_user_id uuid;
  v_remaining bigint;
  v_constraint text;
begin
  if p_case_id is null or p_actor_id is null or p_review_reference is null
    or p_review_reference !~ '^[A-Za-z0-9._:-]{8,100}$' or p_decision is null
    or p_decision not in ('replacement_verified','remaining_reversed') then
    return jsonb_build_object('ok',false,'code','invalid_resolution_reference');
  end if;
  if (p_decision='replacement_verified' and (p_payment_id is null or p_payment_id !~ '^manual_qr_sha256:[0-9a-f]{64}$'
      or p_amount_minor is null or p_amount_minor<=0 or p_currency is null or p_currency not in ('EUR','CZK')))
    or (p_decision='remaining_reversed' and (p_payment_id is not null or p_amount_minor is not null or p_currency is not null)) then
    return jsonb_build_object('ok',false,'code','invalid_payment_evidence');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Correction resolution requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into c from public.artales_economic_correction_cases where id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','case_not_found'); end if;
  select user_id into v_user_id from public.orders where id=c.order_id;
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into o from public.orders where id=c.order_id for update;
  if not found or o.user_id is distinct from v_user_id or o.metadata->>'economic_correction_case_id' is distinct from c.id::text then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=c.id;
  if found then
    if r.decision is distinct from p_decision or r.actor_id is distinct from p_actor_id
      or r.review_reference is distinct from p_review_reference
      or r.replacement_payment_id is distinct from p_payment_id
      or r.replacement_amount_minor is distinct from p_amount_minor
      or r.replacement_currency is distinct from p_currency then
      return jsonb_build_object('ok',false,'code','resolution_conflict');
    end if;
  else
    if c.outcome<>'review_required' or c.reason='customer_withdrawal' or c.emission_id is null
      or o.status<>'fulfilled' or o.payment_status<>'paid'
      or not artales_economic_private.at_emission_is_held(c.emission_id,v_user_id) then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    select * into e from public.reader_credit_ledger where id=c.emission_id and user_id=v_user_id;
    if not found then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
    v_remaining:=artales_economic_private.emission_remaining(e.id,v_user_id);
    if v_remaining is null or v_remaining<0 or v_remaining>e.amount then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if p_decision='replacement_verified' then
      if c.reason<>'payment_failure' or o.provider<>'manual_qr' then
        return jsonb_build_object('ok',false,'code','reconciliation_required');
      end if;
      if p_amount_minor is distinct from o.total_amount_cents or p_currency is distinct from o.currency then
        return jsonb_build_object('ok',false,'code','payment_terms_mismatch');
      end if;
      if p_payment_id=o.provider_payment_id then
        return jsonb_build_object('ok',false,'code','payment_identity_conflict');
      end if;
      insert into public.artales_economic_correction_resolutions
        (case_id,actor_id,decision,review_reference,held_at_released,replacement_payment_id,replacement_amount_minor,replacement_currency)
        values(c.id,p_actor_id,p_decision,p_review_reference,v_remaining,p_payment_id,p_amount_minor,p_currency) returning * into r;
    else
      if v_remaining=0 then return jsonb_build_object('ok',false,'code','no_recoverable_at'); end if;
      insert into public.artales_economic_correction_resolutions
        (case_id,actor_id,decision,review_reference,held_at_released,reversal_id,reversed_at_credit,unsettled_at_credit)
        values(c.id,p_actor_id,p_decision,p_review_reference,0,gen_random_uuid(),v_remaining,e.amount::bigint-v_remaining)
        returning * into r;
      insert into public.reader_credit_ledger(id,user_id,credit_type,amount,source,note,metadata)
        values(r.reversal_id,v_user_id,'at_credit',-r.reversed_at_credit::integer,'admin_adjustment','Reviewed remaining AT correction',
          jsonb_build_object('correction_case_id',c.id,'correction_resolution_id',r.id,'order_id',c.order_id,
            'reversed_emission_id',c.emission_id,'reason',c.reason));
    end if;
  end if;
  return jsonb_build_object('ok',true,'code',r.decision,'case_id',r.case_id,'resolution_id',r.id,
    'held_at_released',r.held_at_released,'replacement_amount_minor',r.replacement_amount_minor,'replacement_currency',r.replacement_currency,
    'reversal_id',r.reversal_id,'reversed_at_credit',r.reversed_at_credit,'unsettled_at_credit',r.unsettled_at_credit,
    'external_refund','not_performed');
exception when unique_violation then
  get stacked diagnostics v_constraint=constraint_name;
  if v_constraint in ('artales_payment_identity_registry_pkey','artales_verified_provider_payment_uidx') then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  end if;
  raise;
end;
$$;
revoke execute on function public.artales_settle_economic_correction(uuid,uuid,text,text,text,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.artales_settle_economic_correction(uuid,uuid,text,text,text,integer,text) to service_role;

create or replace function public.artales_read_economic_correction(p_case_id uuid,p_actor_id uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare c public.artales_economic_correction_cases%rowtype;
  o public.orders%rowtype;
  e public.reader_credit_ledger%rowtype;
  r public.artales_economic_correction_resolutions%rowtype;
  remaining bigint;
  held bigint:=0;
  provenance text:='no_proven_emission';
  v_allocations jsonb:='[]';
begin
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into c from public.artales_economic_correction_cases where id=p_case_id;
  if not found then return jsonb_build_object('ok',false,'code','case_not_found'); end if;
  select * into o from public.orders where id=c.order_id;
  if not found or o.user_id is null or o.metadata->>'economic_correction_case_id' is distinct from c.id::text then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  if c.emission_id is not null then
    select * into e from public.reader_credit_ledger where id=c.emission_id and user_id=o.user_id
      and credit_type='at_credit' and source='purchase' and amount>0 and metadata->>'order_id'=o.id::text;
    if not found then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
    remaining:=artales_economic_private.emission_remaining(e.id,e.user_id);
    provenance:=case when remaining is null then 'unclassified_history' else 'allocated' end;
    if remaining is not null then
      if remaining<0 or remaining>e.amount then return jsonb_build_object('ok',false,'code','reconciliation_required'); end if;
      if artales_economic_private.at_emission_is_held(e.id,e.user_id) then held:=remaining; end if;
      select coalesce(jsonb_agg(jsonb_build_object(
        'debit_id',d.id,'source',d.source,'kind',d.metadata->>'kind',
        'allocated_at',a.quantity,'debit_at',-(d.amount::bigint),
        'entitlement_id',d.metadata->'economic_benefit_v1'->>'entitlement_id',
        'allowance_id',d.metadata->'economic_benefit_v1'->>'allowance_id',
        'member_claims',(select coalesce(jsonb_agg(jsonb_build_object('debit_id',m.id,'quantity',ma.quantity,
          'entitlement_id',m.metadata->'economic_benefit_v1'->>'entitlement_id') order by m.created_at,m.id),'[]'::jsonb)
          from artales_economic_private.member_allocations ma join public.reader_member_unlock_ledger m on m.id=ma.debit_id
          where ma.emission_id::text=d.metadata->'economic_benefit_v1'->>'allowance_id' and ma.user_id=e.user_id)
        ) order by d.created_at,d.id),'[]'::jsonb)
        into v_allocations
        from artales_economic_private.at_allocations a join public.reader_credit_ledger d on d.id=a.debit_id
        where a.emission_id=e.id and a.user_id=e.user_id;
    end if;
  end if;
  select * into r from public.artales_economic_correction_resolutions where case_id=c.id;
  return jsonb_build_object('ok',true,'case_id',c.id,'order_id',c.order_id,'reason',c.reason,'original_outcome',c.outcome,
    'provenance',provenance,'emission_id',c.emission_id,'issued_at',e.amount,'remaining_at',remaining,'held_at',held,
    'allocations',v_allocations,'resolution_id',r.id,'resolution',r.decision,'review_reference',r.review_reference,
    'held_at_released',r.held_at_released,'resolved_at',r.created_at,'external_refund','not_performed',
    'replacement_amount_minor',r.replacement_amount_minor,'replacement_currency',r.replacement_currency,
    'reversal_id',r.reversal_id,'reversed_at_credit',r.reversed_at_credit,'unsettled_at_credit',r.unsettled_at_credit,
    'can_replace',coalesce(c.outcome='review_required' and c.reason='payment_failure' and r.id is null
      and remaining is not null and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.provider='manual_qr' and o.status='fulfilled' and o.payment_status='paid',false),
    'can_reverse',coalesce(c.outcome='review_required' and c.reason in ('fraud','payment_failure','admin_error')
      and r.id is null and remaining>0 and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.status='fulfilled' and o.payment_status='paid',false),
    'can_dismiss',coalesce(c.outcome='review_required' and c.reason<>'customer_withdrawal' and r.id is null
      and remaining is not null and artales_economic_private.at_emission_is_held(e.id,e.user_id)
      and o.status='fulfilled' and o.payment_status='paid',false));
end;
$$;

do $$
declare r text;
begin
  foreach r in array array['anon','authenticated','service_role'] loop
    if has_function_privilege(r,'artales_economic_private.reserve_payment_identity()','EXECUTE')
      or has_function_privilege(r,'artales_economic_private.verify_remaining_reversal()','EXECUTE')
      or has_table_privilege(r,'artales_economic_private.payment_identity_registry','INSERT,UPDATE,DELETE,TRUNCATE')
      or (r<>'service_role' and has_table_privilege(r,'artales_economic_private.payment_identity_registry','SELECT'))
      or (r='service_role' and not has_table_privilege(r,'artales_economic_private.payment_identity_registry','SELECT'))
      or (r<>'service_role' and has_function_privilege(r,'public.artales_settle_economic_correction(uuid,uuid,text,text,text,integer,text)','EXECUTE'))
      or (r='service_role' and not has_function_privilege(r,'public.artales_settle_economic_correction(uuid,uuid,text,text,text,integer,text)','EXECUTE')) then
      raise exception 'Unexpected C2d.2 identity/settlement ACL for %',r;
    end if;
  end loop;
end;
$$;
