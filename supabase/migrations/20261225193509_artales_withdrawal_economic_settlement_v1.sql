-- C3c: withdrawal-only reservation and reviewed settlement. No bank action.
-- Atomic migration; requires C3b intake. No historical reservation inference.
DO $withdrawal_settlement_atomic$
BEGIN
set local lock_timeout='5s';
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261225191652') then
 raise exception 'C3c requires applied C3b';
end if;
lock table public.profiles in exclusive mode;
lock table public.reader_credit_ledger,public.reader_member_unlock_ledger,public.reader_entitlements in share row exclusive mode;
-- Refuse an unexpected live body before replacing any canonical economic RPC.
-- The exact predecessor bodies were verified against the production catalog.
if exists (
 select 1 from (values
 ('public.artales_guard_customer_credit_debit()','d39cf6737b7b04d0417a998737199a39'),
 ('artales_economic_private.allocate_at_entry()','bbb824f415786330d4a1e5efda66b917'),
 ('public.artales_open_economic_correction(uuid,uuid,text)','457a808e2c039a141c69f5a788331f7e'),
 ('public.activate_reader_membership_with_credits(uuid,text,integer,integer,integer,boolean,uuid)','70be75ca4e12941507860ed65e1ce833'),
 ('public.use_at_credit_online_unlock(uuid,uuid)','40d6155bc32d0ec5cd2dc36b5f41054b'),
 ('public.artales_gift_reader_credit(uuid,integer,uuid)','da2a61f30a8e5930ba2f17ca6118e03a'),
 ('public.artales_read_wallet_totals(uuid)','3bc6840d69f6094cfdd9da1b7fa7fdbd'),
 ('public.artales_guard_member_allowance()','b6a743bdea03f3929ca5566f6e54cda5'),
 ('artales_economic_private.allocate_member_entry()','a1801d058140ae05bb682238d4309306')
 ) expected(signature,body_hash)
 left join pg_catalog.pg_proc p on p.oid=pg_catalog.to_regprocedure(expected.signature)
 where pg_catalog.md5(p.prosrc) is distinct from expected.body_hash
) then raise exception 'C3c canonical economic function drift';end if;

create table artales_legal_private.withdrawal_holds (
 order_id uuid primary key,
 case_id uuid not null,
 user_id uuid not null,
 emission_id uuid not null unique,
 notice_id uuid,
 actor_id uuid not null,
 issued bigint not null check(issued>0),
 quantity bigint not null check(quantity between 0 and issued),
 recorded_at timestamptz not null default clock_timestamp()
);
create index withdrawal_holds_user_idx on artales_legal_private.withdrawal_holds(user_id);
create index withdrawal_holds_case_idx on artales_legal_private.withdrawal_holds(case_id);
create table artales_legal_private.withdrawal_decisions (
 id uuid primary key,
 order_id uuid not null references artales_legal_private.withdrawal_holds(order_id),
 case_id uuid not null,
 user_id uuid not null,
 actor_id uuid not null,
 kind text not null check(kind in ('release','reverse','revoke')),
 note text not null check(length(btrim(note)) between 1 and 2000),
 entitlement_id uuid,
 funding_debit_id uuid,
 funding_ledger text check(funding_ledger in ('at','member')),
 at_quantity bigint not null default 0 check(at_quantity>=0),
 at_reversal_id uuid unique,
 allowance_id uuid,
 member_quantity bigint not null default 0 check(member_quantity>=0),
 member_reversal_id uuid unique,
 recorded_at timestamptz not null default clock_timestamp(),
 check((kind='revoke')=(entitlement_id is not null and funding_debit_id is not null and funding_ledger is not null)),
 check((kind='reverse')=(at_reversal_id is not null and at_quantity>0)),
 check((member_reversal_id is not null)=(member_quantity>0)),
 check(member_quantity=0 or (kind='revoke' and allowance_id is not null))
);
create unique index withdrawal_one_credit_decision on artales_legal_private.withdrawal_decisions(order_id) where kind in ('release','reverse');
create unique index withdrawal_one_funding_revocation on artales_legal_private.withdrawal_decisions(funding_ledger,funding_debit_id) where kind='revoke';
create index withdrawal_decisions_case_idx on artales_legal_private.withdrawal_decisions(case_id,recorded_at);
alter table artales_legal_private.withdrawal_holds enable row level security;
alter table artales_legal_private.withdrawal_decisions enable row level security;
revoke all on artales_legal_private.withdrawal_holds,artales_legal_private.withdrawal_decisions from public,anon,authenticated,service_role;
grant select,insert on artales_legal_private.withdrawal_holds,artales_legal_private.withdrawal_decisions to service_role;
create trigger withdrawal_hold_no_rewrite before update or delete on artales_legal_private.withdrawal_holds for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger withdrawal_hold_no_truncate before truncate on artales_legal_private.withdrawal_holds for each statement execute function artales_legal_private.deny_legal_history_rewrite();
create trigger withdrawal_decision_no_rewrite before update or delete on artales_legal_private.withdrawal_decisions for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger withdrawal_decision_no_truncate before truncate on artales_legal_private.withdrawal_decisions for each statement execute function artales_legal_private.deny_legal_history_rewrite();

create function artales_legal_private.withdrawal_hold_active(p_emission uuid,p_user uuid)
returns boolean language sql stable security invoker set search_path=pg_catalog as $fn$
 select exists(select 1 from artales_legal_private.withdrawal_holds h where h.emission_id=p_emission and h.user_id=p_user and h.quantity>0
   and not exists(select 1 from artales_legal_private.withdrawal_decisions d where d.order_id=h.order_id and d.kind in ('release','reverse')))
$fn$;
create function artales_legal_private.withdrawal_held_total(p_user uuid)
returns bigint language sql stable security invoker set search_path=pg_catalog as $fn$
 select coalesce(sum(h.quantity),0)::bigint from artales_legal_private.withdrawal_holds h
 where h.user_id=p_user and artales_legal_private.withdrawal_hold_active(h.emission_id,h.user_id)
$fn$;
create function artales_legal_private.withdrawal_available_at(p_user uuid)
returns bigint language sql stable security invoker set search_path=pg_catalog as $fn$
 select coalesce(sum(amount::bigint),0)-artales_legal_private.withdrawal_held_total(p_user) from public.reader_credit_ledger where user_id=p_user and credit_type='at_credit'
$fn$;

-- No blanket freeze, no guessed legacy allocation. The same profile/order lock
-- as C1/C2 makes the reserved quantity exactly the remaining registered emission.
create function artales_legal_private.reserve_withdrawal(p_case uuid,p_actor uuid,p_notice uuid)
returns text language plpgsql security invoker set search_path=pg_catalog set application_name='artales_withdrawal_reserve' as $fn$
declare c public.artales_customer_cases%rowtype; o public.orders%rowtype; e public.reader_credit_ledger%rowtype; h artales_legal_private.withdrawal_holds%rowtype; remaining bigint;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Withdrawal requires READ COMMITTED';end if;
 select * into c from public.artales_customer_cases where id=p_case;
 if not found or c.category<>'refund' or c.status='closed' or c.order_id is null then return 'review_only';end if;
 if p_notice is null then
  if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 else
  if not exists(select 1 from artales_legal_private.withdrawal_case_links l where l.notice_id=p_notice and l.case_id=c.id and l.user_id=c.user_id and l.order_id=c.order_id and l.linked_by=p_actor) then raise exception 'invalid_notice_link';end if;
 end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-customer-case:'||c.user_id::text,0));
 select * into c from public.artales_customer_cases where id=p_case and status<>'closed' for update;
 if not found or c.category<>'refund' or c.order_id is null then return 'review_only';end if;
 perform 1 from public.profiles where id=c.user_id for update;
 if not found then return 'review_only';end if;
 select * into o from public.orders where id=c.order_id and user_id=c.user_id for update;
 if not found then return 'review_only';end if;
 select * into h from artales_legal_private.withdrawal_holds where order_id=o.id;
 if found then return case when h.case_id=c.id then 'already_registered' else 'other_case' end;end if;
 if o.status<>'fulfilled' or o.payment_status<>'paid' or o.fulfilled_at is null or nullif(o.provider_payment_id,'') is null
  or o.metadata->>'checkout_kind' is distinct from 'credit_topup'
  or not coalesce(o.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',o.id),false)
  or not coalesce(o.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',o.id,'provider',o.provider,'amount_minor',o.total_amount_cents,'currency',o.currency,'verification_method','admin_attestation'),false)
  or exists(select 1 from public.artales_economic_correction_cases where order_id=o.id)
 then return 'review_only';end if;
 select * into e from public.reader_credit_ledger where credit_type='at_credit' and source='purchase' and metadata->>'order_id'=o.id::text;
 if not found or e.user_id is distinct from c.user_id or e.amount<=0 or e.metadata->>'emission_kind' is distinct from 'purchase'
  or o.metadata->'economic_fulfillment_v1'->>'emission_id' is distinct from e.id::text
  or o.metadata->'economic_fulfillment_v1'->>'issued_at_credit' is distinct from e.amount::text then return 'review_only';end if;
 remaining:=artales_economic_private.emission_remaining(e.id,c.user_id);
 if remaining is null or remaining<0 or remaining>e.amount then return 'review_only';end if;
 insert into artales_legal_private.withdrawal_holds(order_id,case_id,user_id,emission_id,notice_id,actor_id,issued,quantity)
 values(o.id,c.id,c.user_id,e.id,p_notice,p_actor,e.amount,remaining);
 update public.artales_customer_cases set revision=revision+1,updated_at=clock_timestamp() where id=c.id;
 return 'registered';
end;$fn$;
create function artales_legal_private.reserve_linked_withdrawal()
returns trigger language plpgsql security invoker set search_path=pg_catalog as $fn$
begin
 -- A failed economic check cannot erase a legal notice. The admin dossier
 -- explicitly shows review-only if no reservation was registered.
 begin
  perform artales_legal_private.reserve_withdrawal(new.case_id,new.linked_by,new.notice_id);
 exception when others then
  raise warning 'Withdrawal economic reservation requires manual review (%)',sqlstate;
 end;
 return new;
end;$fn$;
create trigger withdrawal_reserve_after_link after insert on artales_legal_private.withdrawal_case_links for each row execute function artales_legal_private.reserve_linked_withdrawal();

-- PostgREST must never be able to fabricate an insert through generic table APIs.
-- The service-role RPC's application scope also mirrors the existing C1/C2 boundary.
create function artales_legal_private.guard_withdrawal_evidence()
returns trigger language plpgsql security invoker set search_path=pg_catalog as $fn$
begin
 if current_user<>'service_role' or current_setting('application_name',true) is distinct from
   (case when tg_table_name='withdrawal_holds' then 'artales_withdrawal_reserve' else 'artales_withdrawal_decide' end) then
   raise exception 'Withdrawal evidence requires canonical RPC' using errcode='23514';
 end if;
 return new;
end;$fn$;
create trigger withdrawal_hold_insert_guard before insert on artales_legal_private.withdrawal_holds for each row execute function artales_legal_private.guard_withdrawal_evidence();
create trigger withdrawal_decision_insert_guard before insert on artales_legal_private.withdrawal_decisions for each row execute function artales_legal_private.guard_withdrawal_evidence();

-- Older fraud/correction paths must never withdraw a currently reserved emission.
create function artales_legal_private.prevent_close_held_withdrawal()
returns trigger language plpgsql security invoker set search_path=pg_catalog as $fn$
begin
 if new.status='closed' and old.status<>'closed' and exists(
  select 1 from artales_legal_private.withdrawal_holds h where h.case_id=new.id and artales_legal_private.withdrawal_hold_active(h.emission_id,h.user_id))
 then raise exception 'withdrawal_hold_pending';end if;
 return new;
end;$fn$;
create trigger withdrawal_case_close_guard before update of status on public.artales_customer_cases for each row execute function artales_legal_private.prevent_close_held_withdrawal();


-- Replace exactly the canonical wallet/allocator functions; keep existing scopes and grants.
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
    if new.source in ('credit_spend','contribution') then v_balance:=v_balance-artales_legal_private.withdrawal_held_total(new.user_id); end if;
    if v_balance < -(new.amount::numeric) then
      if new.source in ('credit_spend','contribution') then
        raise exception 'Insufficient balance for customer debit' using errcode='23514';
      end if;
      raise exception 'Insufficient balance for AT correction' using errcode='23514';
    end if;
    if new.source='admin_adjustment' then
      if new.metadata ? 'withdrawal_action_id' then
        if not exists(select 1 from artales_legal_private.withdrawal_decisions d
          join artales_legal_private.withdrawal_holds h on h.order_id=d.order_id
          where d.id::text=new.metadata->>'withdrawal_action_id' and d.kind='reverse' and d.at_reversal_id=new.id
            and d.user_id=new.user_id and d.at_quantity=-(new.amount::bigint)
            and h.user_id=new.user_id and h.quantity=d.at_quantity and h.order_id::text=new.metadata->>'order_id'
            and h.emission_id::text=new.metadata->>'reversed_emission_id'
            and artales_economic_private.emission_remaining(h.emission_id,h.user_id)=h.quantity)
        then raise exception 'Withdrawal reversal requires exact decision' using errcode='23514';end if;
        return new;
      end if;
      if exists(select 1 from artales_legal_private.withdrawal_holds h where h.emission_id::text=new.metadata->>'reversed_emission_id' and h.user_id=new.user_id and artales_legal_private.withdrawal_hold_active(h.emission_id,h.user_id))
      then raise exception 'Emission reserved for withdrawal' using errcode='23514';end if;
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
      ) then raise exception 'AT correction requires original emission case' using errcode='23514'; end if;
    elsif new.source not in ('credit_spend','contribution') then
      raise exception 'Unrecognized negative AT operation' using errcode='23514';
    end if;
  end if;
  return new;
end;
$$;

create or replace function artales_economic_private.allocate_at_entry()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
declare
  need bigint;
  available bigint;
  take bigint;
  b record;
begin
  if new.credit_type<>'at_credit' or new.amount=0 then return new; end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'AT allocation requires READ COMMITTED' using errcode='25000';
  end if;
  -- Repeat the account lock explicitly, in the same order as C1b.
  perform 1 from public.profiles where id=new.user_id for update;
  if not found then raise exception 'AT allocation account missing' using errcode='23514'; end if;
  if new.amount>0 then
    insert into artales_economic_private.at_emissions(emission_id,user_id) values(new.id,new.user_id);
    return new;
  end if;
  need:=-(new.amount::bigint);
  if new.source='admin_adjustment' then
    -- C1b validates the original case/order/emission and magnitude. Never FIFO
    -- an administrative reversal: only its exact registered issuance may pay.
    available:=artales_economic_private.emission_remaining((new.metadata->>'reversed_emission_id')::uuid,new.user_id);
    if available is distinct from need then
      raise exception 'AT reversal emission is not entirely available' using errcode='23514';
    end if;
    insert into artales_economic_private.at_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,(new.metadata->>'reversed_emission_id')::uuid,need);
    return new;
  end if;
  if new.source not in ('credit_spend','contribution') then
    raise exception 'Unrecognized AT allocation debit' using errcode='23514';
  end if;
  -- Oldest value first: consume uncertain opening pool before registered
  -- emissions. Do not equate opening consumption with any historical issuance.
  select (l.quantity::numeric-coalesce((select sum(a.quantity)
       from artales_economic_private.at_allocations a where a.legacy_user_id=l.user_id),0))::bigint
    into available from artales_economic_private.at_legacy_opening l where l.user_id=new.user_id;
  if available<0 then raise exception 'Corrupt AT opening allocation' using errcode='23514'; end if;
  if available>0 then
    take:=least(need,available);
    insert into artales_economic_private.at_allocations(debit_id,user_id,legacy_user_id,quantity)
      values(new.id,new.user_id,new.user_id,take);
    need:=need-take;
  end if;
  for b in select emission_id from artales_economic_private.at_emissions
    where user_id=new.user_id order by allocation_order
  loop
    exit when need=0;
    available:=artales_economic_private.emission_remaining(b.emission_id,new.user_id);
    if available is null or available<0 then
      raise exception 'Corrupt AT emission allocation' using errcode='23514';
    end if;
    if available=0 or artales_legal_private.withdrawal_hold_active(b.emission_id,new.user_id) then continue; end if;
    take:=least(need,available);
    insert into artales_economic_private.at_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,b.emission_id,take);
    need:=need-take;
  end loop;
  if need<>0 then raise exception 'AT allocation coverage incomplete' using errcode='23514'; end if;
  return new;
end;
$$;

create or replace function public.artales_open_economic_correction(p_order_id uuid,p_actor_id uuid,p_reason text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c1_qr_rpc_scope'
as $$
declare
  v_user_id uuid;
  v_order public.orders%rowtype;
  v_emission public.reader_credit_ledger%rowtype;
  v_case public.artales_economic_correction_cases%rowtype;
  v_reason text;
  v_emission_id uuid;
  v_reversal_id uuid;
  v_quantity integer:=0;
begin
  if p_order_id is null or p_actor_id is null or p_reason is null
    or p_reason not in ('fraud','customer_withdrawal','payment_failure','admin_error') then
    return jsonb_build_object('ok',false,'code','invalid_correction_reason');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select user_id into v_user_id from public.orders where id=p_order_id;
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','order_not_found'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or v_order.user_id is distinct from v_user_id then return jsonb_build_object('ok',false,'code','order_changed'); end if;
  if exists(select 1 from artales_legal_private.withdrawal_holds where order_id=p_order_id) then return jsonb_build_object('ok',false,'code','withdrawal_case_exists');end if;
  select * into v_case from public.artales_economic_correction_cases where order_id=p_order_id;
  if found then
    if v_order.metadata->>'economic_correction_case_id' is distinct from v_case.id::text then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if v_case.reason<>p_reason then return jsonb_build_object('ok',false,'code','correction_reason_conflict'); end if;
  else
    if exists(select 1 from artales_legal_private.withdrawal_case_links l
      join public.artales_customer_cases c on c.id=l.case_id and c.user_id=l.user_id
      where l.order_id=p_order_id and c.status<>'closed')
    then return jsonb_build_object('ok',false,'code','withdrawal_case_exists');end if;
    -- C3c owns new withdrawal settlements. An obsolete caller must not create
    -- a review_required case that would permanently fence the new dossier.
    if p_reason='customer_withdrawal' then return jsonb_build_object('ok',false,'code','withdrawal_case_required');end if;
    if v_order.metadata ? 'economic_correction_case_id' then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if v_order.status not in ('paid','fulfilled','refunded')
      or v_order.payment_status not in ('paid','refunded','partially_refunded') then
      return jsonb_build_object('ok',false,'code','invalid_order_state');
    end if;
    -- Nonfraud payment failure needs a separate reviewed settlement.
    if p_reason='payment_failure' then v_reason:='replacement_payment_or_unwind_review';
    elsif v_order.status<>'fulfilled' or v_order.payment_status<>'paid'
      or v_order.fulfilled_at is null or nullif(v_order.provider_payment_id,'') is null
      or not coalesce(v_order.metadata->'economic_fulfillment_v1' @> jsonb_build_object('ok',true,'order_id',p_order_id),false)
      or not coalesce(v_order.metadata->'economic_payment_v1' @> jsonb_build_object('order_id',p_order_id,'provider',v_order.provider,
          'amount_minor',v_order.total_amount_cents,'currency',v_order.currency,'verification_method','admin_attestation'),false)
      then v_reason:='unproven_payment_or_fulfillment';
    elsif v_order.metadata->>'checkout_kind' is distinct from 'credit_topup' then
      v_reason:='no_at_emission_to_reverse';
    else
      select * into v_emission from public.reader_credit_ledger where credit_type='at_credit' and source='purchase'
         and metadata->>'order_id'=p_order_id::text;
      if not found or v_emission.user_id is distinct from v_user_id or v_emission.amount<=0
        or v_emission.metadata->>'emission_kind' is distinct from 'purchase'
        or v_order.metadata->'economic_fulfillment_v1'->>'emission_id' is distinct from v_emission.id::text
        or v_order.metadata->'economic_fulfillment_v1'->>'issued_at_credit' is distinct from v_emission.amount::text then
        v_reason:='unproven_emission';
      else
        v_emission_id:=v_emission.id;
        -- Only a registered, entirely available emission is reversible.
        -- An unclassified historical emission is not evidence.
        if artales_economic_private.emission_remaining(v_emission.id,v_user_id) is distinct from v_emission.amount::bigint
           then v_reason:='allocation_or_consumption_review';
        else v_reversal_id:=gen_random_uuid(); v_quantity:=v_emission.amount;
        end if;
      end if;
    end if;
    insert into public.artales_economic_correction_cases(order_id,actor_id,reason,outcome,review_reason,emission_id,reversal_id,reversed_at_credit)
    values(p_order_id,p_actor_id,p_reason,case when v_reason is null then 'internal_corrected' else 'review_required' end,
      v_reason,v_emission_id,v_reversal_id,v_quantity) returning * into v_case;
    update public.orders set metadata=metadata||jsonb_build_object('economic_correction_case_id',v_case.id),updated_at=clock_timestamp()
      where id=p_order_id;
    if v_case.outcome='internal_corrected' then
      insert into public.reader_credit_ledger(id,user_id,credit_type,amount,source,note,metadata)
      values(v_case.reversal_id,v_user_id,'at_credit',-v_case.reversed_at_credit,'admin_adjustment','AT emission correction',
        jsonb_build_object('correction_case_id',v_case.id,'order_id',p_order_id,'reversed_emission_id',v_case.emission_id,'reason',p_reason));
    end if;
  end if;
  return jsonb_build_object('ok',true,'code',v_case.outcome,'case_id',v_case.id,'order_id',p_order_id,
    'review_reason',v_case.review_reason,'emission_id',v_case.emission_id,'reversal_id',v_case.reversal_id,
    'reversed_at_credit',v_case.reversed_at_credit,'external_refund','not_performed');
end;
$$;

create or replace function public.activate_reader_membership_with_credits(
  p_user_id uuid,
  p_tier text,
  p_price_at integer,
  p_member_unlocks integer,
  p_bonus_at integer,
  p_library_access boolean,
  p_request_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_existing_other text;
  v_plan public.membership_plans%rowtype;
  v_base_start timestamptz;
  v_starts_at timestamptz;
  v_expires_at timestamptz;
  v_request jsonb := jsonb_build_object('kind','membership_activation','tier',p_tier,'price_at',p_price_at,'member_unlocks',p_member_unlocks,'bonus_at',p_bonus_at,'library_access',p_library_access);
  v_previous jsonb;
  v_result jsonb;
  v_debit_id uuid := gen_random_uuid();
  v_entitlement_id uuid := gen_random_uuid();
  v_allowance_id uuid;
begin
  if p_tier is null or p_tier not in ('basic', 'plus', 'library') then
    return jsonb_build_object('ok', false, 'code', 'invalid_tier');
  end if;

  if p_price_at is null or p_price_at <= 0 then
    return jsonb_build_object('ok', false, 'code', 'invalid_price');
  end if;

  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  if p_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_id_required');
  end if;
  select metadata into v_previous
  from public.reader_credit_ledger
  where user_id = p_user_id and metadata ? 'economic_request_id'
    and metadata->>'economic_request_id' = p_request_id::text;
  if found then
    if v_previous->'economic_request' is distinct from v_request
       or v_previous->'economic_result' is null then
      return jsonb_build_object('ok', false, 'code', 'request_conflict');
    end if;
    return v_previous->'economic_result';
  end if;

  -- The existing wallet-cleanup migration mirrors founding AT values in the
  -- historical intro_price_eur field. Compare the server pricebook snapshot;
  -- do not convert currency or silently charge a different price.
  select * into v_plan
  from public.membership_plans
  where code = p_tier and is_active = true
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_tier');
  end if;
  if v_plan.intro_price_eur is distinct from p_price_at::numeric
     or v_plan.monthly_online_unlocks is distinct from p_member_unlocks
     or p_bonus_at is distinct from 0
     or v_plan.monthly_at_credits is distinct from 0
     or v_plan.unlimited_online_reading is distinct from p_library_access then
    return jsonb_build_object('ok', false, 'code', 'membership_terms_mismatch');
  end if;

  select artales_legal_private.withdrawal_available_at(p_user_id) into v_balance;

  if v_balance < p_price_at then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit', 'balance', v_balance);
  end if;

  select metadata->>'plan'
    into v_existing_other
  from public.reader_entitlements
  where user_id = p_user_id
    and entitlement_type = 'membership_access'
    and is_active = true
    and coalesce(expires_at, v_now) > v_now
    and coalesce(metadata->>'plan', '') <> p_tier
  order by expires_at desc nulls last
  limit 1;

  if v_existing_other is not null then
    return jsonb_build_object('ok', false, 'code', 'other_membership_active', 'active_tier', v_existing_other);
  end if;

  select max(expires_at)
    into v_base_start
  from public.reader_entitlements
  where user_id = p_user_id
    and entitlement_type = 'membership_access'
    and is_active = true
    and coalesce(metadata->>'plan', '') = p_tier
    and expires_at > v_now;

  v_starts_at := greatest(v_now, coalesce(v_base_start, v_now));
  v_expires_at := v_starts_at + interval '30 days';

  if p_member_unlocks > 0 then v_allowance_id := gen_random_uuid(); end if;
  v_result := jsonb_build_object(
    'ok', true,
    'code', 'activated',
    'plan', p_tier,
    'starts_at', v_starts_at,
    'expires_at', v_expires_at,
    'price_at', p_price_at,
    'bonus_at', 0,
    'member_unlocks', p_member_unlocks,
    'entitlement_id', v_entitlement_id,
    'allowance_id', v_allowance_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - p_price_at
  );

  insert into public.reader_credit_ledger (
    id,
    user_id,
    amount,
    source,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -p_price_at,
    'credit_spend',
    'Membership activation: ' || p_tier,
    jsonb_build_object(
      'kind', 'membership_activation',
      'plan', p_tier,
      'period_days', 30,
      'starts_at', v_starts_at,
      'expires_at', v_expires_at,
      'bonus_at', 0,
      'bonus_policy', 'at_wallet_cleanup_v01013j',
      'economic_benefit_v1', jsonb_build_object('entitlement_id',v_entitlement_id,'allowance_id',v_allowance_id),
      'economic_request_id', p_request_id,
      'economic_request', v_request,
      'economic_result', v_result
    )
  );

  if p_member_unlocks > 0 then
    insert into public.reader_member_unlock_ledger (
      id,
      user_id,
      amount,
      source,
      note,
      metadata
    ) values (
      v_allowance_id,
      p_user_id,
      p_member_unlocks,
      'membership_activation',
      'Member online unlocks: ' || p_tier,
      jsonb_build_object(
        'kind', 'membership_unlock_allowance',
        'economic_funding_v1', jsonb_build_object('ledger','at','debit_id',v_debit_id),
        'plan', p_tier,
        'starts_at', v_starts_at,
        'expires_at', v_expires_at
      )
    );
  end if;

  insert into public.reader_entitlements (
    id,
    user_id,
    work_id,
    entitlement_type,
    source,
    is_active,
    starts_at,
    expires_at,
    note,
    metadata
  ) values (
    v_entitlement_id,
    p_user_id,
    null,
    'membership_access',
    'subscription_monthly',
    true,
    v_starts_at,
    v_expires_at,
    'Membership access: ' || p_tier,
    jsonb_build_object(
      'plan', p_tier,
      'price_at', p_price_at,
      'member_unlocks', p_member_unlocks,
      'bonus_at', 0,
      'library_access', p_library_access,
      'period_days', 30,
      'payment_model', 'at_wallet',
      'economic_funding_v1', jsonb_build_object('ledger','at','debit_id',v_debit_id)
    )
  );

  return v_result;
end;
$$;

create or replace function public.use_at_credit_online_unlock(
  p_user_id uuid,
  p_work_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_entitlement_id uuid;
  v_existing boolean;
  v_debit_id uuid := gen_random_uuid();
begin
  if p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true and role::text = 'reader'
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  perform 1 from public.works
  where id = p_work_id and status::text = 'published'
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- Recheck all-library access under the same lock, before taking payment.
  if exists (
    select 1 from public.reader_entitlements
    where user_id = p_user_id and entitlement_type = 'membership_access'
      and is_active = true and starts_at <= v_now
      and (expires_at is null or expires_at > v_now)
      and metadata->>'plan' = 'library'
  ) then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
    and is_active = true
    and starts_at <= v_now
    and (expires_at is null or expires_at > v_now)
  order by created_at desc
  limit 1;

  if v_entitlement_id is not null then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  -- A scheduled legitimate direct grant is not replaced or charged again.
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
  end if;

  select artales_legal_private.withdrawal_available_at(p_user_id) into v_balance;

  if v_balance < 1 then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit', 'balance', v_balance);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
  order by is_active desc,created_at desc,id
  limit 1;
  v_existing := v_entitlement_id is not null;
  if not v_existing then v_entitlement_id := gen_random_uuid(); end if;

  insert into public.reader_credit_ledger (
    id,
    user_id,
    amount,
    source,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -1,
    'credit_spend',
    'Online reading unlock.',
    jsonb_build_object(
      'kind', 'online_unlock_spend',
      'work_id', p_work_id,
      'economic_benefit_v1',jsonb_build_object('entitlement_id',v_entitlement_id,'granted_at',v_now)
    )
  );

  if v_existing then
    update public.reader_entitlements
      set source = 'credit_spend',
          granted_by_user_id = null,
          note = 'Permanent online reading unlocked with 1 AT Credit.',
          is_active = true,
          starts_at = v_now,
          expires_at = null,
          metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object(
            'kind', 'online_unlock_spend',
            'price_at', 1,
            'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',v_debit_id)
          ),
          updated_at = v_now
    where id = v_entitlement_id;
  else
    insert into public.reader_entitlements (
      id,
      user_id,
      work_id,
      entitlement_type,
      source,
      granted_by_user_id,
      is_active,
      starts_at,
      expires_at,
      note,
      metadata
    ) values (
      v_entitlement_id,
      p_user_id,
      p_work_id,
      'online_read',
      'credit_spend',
      null,
      true,
      v_now,
      null,
      'Permanent online reading unlocked with 1 AT Credit.',
      jsonb_build_object(
        'kind', 'online_unlock_spend',
        'price_at', 1,
        'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',v_debit_id)
      )
    )
    returning id into v_entitlement_id;
  end if;

  return jsonb_build_object(
    'ok', true,
    'code', 'credit_unlock_used',
    'work_id', p_work_id,
    'entitlement_id', v_entitlement_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - 1
  );
end;
$$;

create or replace function public.artales_gift_reader_credit(p_user_id uuid, p_amount integer, p_request_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_request jsonb := jsonb_build_object('kind','credit_gift','amount',p_amount);
  v_previous jsonb;
  v_result jsonb;
begin
  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('ok', false, 'code', 'invalid_credit_gift');
  end if;
  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  if p_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_id_required');
  end if;
  select metadata into v_previous
  from public.reader_credit_ledger
  where user_id = p_user_id and metadata ? 'economic_request_id'
    and metadata->>'economic_request_id' = p_request_id::text;
  if found then
    if v_previous->'economic_request' is distinct from v_request
       or v_previous->'economic_result' is null then
      return jsonb_build_object('ok', false, 'code', 'request_conflict');
    end if;
    return v_previous->'economic_result';
  end if;

  select artales_legal_private.withdrawal_available_at(p_user_id) into v_balance;
  if v_balance < p_amount then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit');
  end if;
  v_result := jsonb_build_object('ok',true,'code','credit_gifted','balance_after',v_balance-p_amount);
  insert into public.reader_credit_ledger (user_id,credit_type,amount,source,note,metadata)
  values (p_user_id,'at_credit',-p_amount,'contribution','Dar kreditu projektu ARTales',
    jsonb_build_object('contribution_kind','artales_project_support','amount',p_amount,
      'economic_request_id',p_request_id,'economic_request',v_request,'economic_result',v_result));
  return v_result;
end;
$$;

create or replace function public.artales_read_wallet_totals(p_user_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with account as (
    select id from public.profiles where id=p_user_id and is_active
  ), at_totals as (
    select coalesce(sum(l.amount::numeric),0) as balance,
      coalesce(sum(-(l.amount::numeric)) filter(where l.source='contribution' and l.amount<0),0) as gifted
    from public.reader_credit_ledger l where l.user_id=p_user_id and l.credit_type='at_credit'
  ), member_totals as (
    select coalesce(sum(l.amount::numeric),0) as balance
    from public.reader_member_unlock_ledger l where l.user_id=p_user_id
  ), support as (
    select coalesce(sum(case
      when (o.metadata->>'base_amount_eur_cents') ~ '^[0-9]{1,18}$'
        then case when (o.metadata->>'base_amount_eur_cents')::numeric>0
          then (o.metadata->>'base_amount_eur_cents')::numeric
          when upper(o.currency)='EUR' and o.total_amount_cents>0 then o.total_amount_cents::numeric else 0 end
      when upper(o.currency)='EUR' and o.total_amount_cents>0 then o.total_amount_cents::numeric
      else 0 end),0) as minor
    from public.orders o where o.user_id=p_user_id and o.provider='manual_qr'
      and o.status='fulfilled' and o.metadata->>'checkout_kind'='support'
  )
  select coalesce((select jsonb_build_object('ok',true,
    'at_credit_balance',(a.balance-artales_legal_private.withdrawal_held_total(p_user_id))::text,'at_credit_total',a.balance::text,'at_credit_held',artales_legal_private.withdrawal_held_total(p_user_id)::text,'member_unlock_balance',m.balance::text,
    'gifted_at',a.gifted::text,'patronage_total_at',floor(a.gifted+s.minor/100)::text,
    'membership',(select jsonb_build_object('starts_at',e.starts_at,'expires_at',e.expires_at,'metadata',e.metadata)
       from public.reader_entitlements e where e.user_id=p_user_id and e.entitlement_type='membership_access'
       and e.is_active and e.starts_at<=statement_timestamp() and (e.expires_at is null or e.expires_at>statement_timestamp())
       order by e.expires_at desc nulls last,e.id limit 1))
    from account cross join at_totals a cross join member_totals m cross join support s),
    jsonb_build_object('ok',false,'code','invalid_account'))
$$;

create or replace function public.artales_guard_member_allowance()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare available bigint;
begin
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Member allowance requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id=new.user_id and (new.amount>=0 or is_active or new.source='admin_adjustment') for update;
  if not found then raise exception 'Invalid member allowance account' using errcode='23514'; end if;
  if new.amount<0 then
    if new.source='admin_adjustment' then
      if not exists(select 1 from artales_legal_private.withdrawal_decisions d
       where d.id::text=new.metadata->>'withdrawal_action_id' and d.kind='revoke' and d.member_reversal_id=new.id
        and d.user_id=new.user_id and d.member_quantity=-(new.amount::bigint)
        and d.allowance_id::text=new.metadata->>'withdrawal_member_emission_id'
        and artales_economic_private.member_emission_remaining(d.allowance_id,d.user_id)=d.member_quantity)
       then raise exception 'Member reversal requires exact decision' using errcode='23514';end if;
      return new;
    end if;
    if new.source<>'online_unlock_spend' or new.amount<>-1 then
      raise exception 'Member allowance correction requires separate policy' using errcode='23514';
    end if;
    select coalesce(sum(amount),0) into available from public.reader_member_unlock_ledger where user_id=new.user_id;
    if available < -(new.amount::bigint) then raise exception 'Insufficient member allowance' using errcode='23514'; end if;
  elsif new.source='online_unlock_spend' then
    raise exception 'Invalid member unlock spend' using errcode='23514';
  end if;
  return new;
end;
$$;

create or replace function artales_economic_private.allocate_member_entry()
returns trigger language plpgsql security definer set search_path=pg_catalog
as $$
declare
  need bigint;
  available bigint;
  take bigint;
  b record;
begin
  if new.amount=0 then return new; end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Member allowance allocation requires READ COMMITTED' using errcode='25000';
  end if;
  -- Repeat the account lock explicitly, in the same order as C1b.
  perform 1 from public.profiles where id=new.user_id for update;
  if not found then raise exception 'Member allowance allocation account missing' using errcode='23514'; end if;
  if new.amount>0 then
    insert into artales_economic_private.member_emissions(emission_id,user_id) values(new.id,new.user_id);
    return new;
  end if;
  need:=-(new.amount::bigint);
  if new.source='admin_adjustment' then
    available:=artales_economic_private.member_emission_remaining((new.metadata->>'withdrawal_member_emission_id')::uuid,new.user_id);
    if available is distinct from need then raise exception 'Member withdrawal remainder changed' using errcode='23514';end if;
    insert into artales_economic_private.member_allocations(debit_id,user_id,emission_id,quantity)
    values(new.id,new.user_id,(new.metadata->>'withdrawal_member_emission_id')::uuid,need);
    return new;
  end if;
  if new.source<>'online_unlock_spend' or new.amount<>-1 then
    raise exception 'Unrecognized member allowance debit' using errcode='23514';
  end if;
  -- Oldest value first: consume uncertain opening pool before registered
  -- emissions. Do not equate opening consumption with any historical issuance.
  select (l.quantity::numeric-coalesce((select sum(a.quantity)
       from artales_economic_private.member_allocations a where a.legacy_user_id=l.user_id),0))::bigint
    into available from artales_economic_private.member_legacy_opening l where l.user_id=new.user_id;
  if available<0 then raise exception 'Corrupt member opening allocation' using errcode='23514'; end if;
  if available>0 then
    take:=least(need,available);
    insert into artales_economic_private.member_allocations(debit_id,user_id,legacy_user_id,quantity)
      values(new.id,new.user_id,new.user_id,take);
    need:=need-take;
  end if;
  for b in select emission_id from artales_economic_private.member_emissions
    where user_id=new.user_id order by allocation_order
  loop
    exit when need=0;
    available:=artales_economic_private.member_emission_remaining(b.emission_id,new.user_id);
    if available is null or available<0 then
      raise exception 'Corrupt member emission allocation' using errcode='23514';
    end if;
    if available=0 then continue; end if;
    take:=least(need,available);
    insert into artales_economic_private.member_allocations(debit_id,user_id,emission_id,quantity)
      values(new.id,new.user_id,b.emission_id,take);
    need:=need-take;
  end loop;
  if need<>0 then raise exception 'Member allowance allocation coverage incomplete' using errcode='23514'; end if;
  return new;
end;
$$;

-- Only current grants with reciprocal immutable funding evidence are eligible.
-- A grant re-used after a new purchase has a different funding debit and cannot
-- be revoked by replaying the old order. Mixed membership cost is review-only.
create function artales_legal_private.withdrawal_rights(p_order uuid)
returns table(entitlement_id uuid,funding_debit uuid,funding_ledger text,entitlement_type text,work_id uuid,title text,
 is_active boolean,fully_attributable boolean,allowance_id uuid,allowance_remaining bigint,starts_at timestamptz,expires_at timestamptz) language sql stable security invoker set search_path=pg_catalog as $fn$
 with hold as (select h.* from artales_legal_private.withdrawal_holds h where order_id=p_order),
 at_debits as (
   select d.id,d.user_id,d.metadata,d.amount,
     a.quantity=-(d.amount::bigint) as full
   from hold h join artales_economic_private.at_allocations a on a.emission_id=h.emission_id and a.user_id=h.user_id
   join public.reader_credit_ledger d on d.id=a.debit_id and d.user_id=h.user_id
   where d.source='credit_spend' and d.credit_type='at_credit' and d.amount<0
 ), member_debits as (
   select md.id,md.user_id,md.metadata,p.full as full
   from at_debits p
   join public.reader_member_unlock_ledger ml on ml.id::text=p.metadata->'economic_benefit_v1'->>'allowance_id'
       and ml.user_id=p.user_id and ml.amount>0 and ml.source='membership_activation'
       and ml.metadata->'economic_funding_v1'=jsonb_build_object('ledger','at','debit_id',p.id)
   join artales_economic_private.member_allocations ma on ma.emission_id=ml.id and ma.user_id=p.user_id
   join public.reader_member_unlock_ledger md on md.id=ma.debit_id and md.user_id=p.user_id
   where p.metadata->>'kind'='membership_activation' and md.source='online_unlock_spend' and md.amount=-1 and ma.quantity=1
 )
 select e.id,d.id,'at',e.entitlement_type,e.work_id,coalesce(to_jsonb(w)->>'title',e.metadata->>'plan',e.work_id::text),
  e.is_active,d.full,
  ml.id,case when e.entitlement_type='membership_access' then
    case when d.metadata->'economic_benefit_v1'->>'allowance_id' is null and d.metadata->'economic_request'->>'member_unlocks'='0' then 0::bigint
    when ml.id is not null then artales_economic_private.member_emission_remaining(ml.id,d.user_id) else null end
  else 0::bigint end,e.starts_at,e.expires_at
 from at_debits d join public.reader_entitlements e on e.id::text=d.metadata->'economic_benefit_v1'->>'entitlement_id' and e.user_id=d.user_id
   and e.metadata->'economic_funding_v1'=jsonb_build_object('ledger','at','debit_id',d.id)
   and ((e.entitlement_type='online_read' and d.metadata->>'kind'='online_unlock_spend' and d.amount=-1)
     or (e.entitlement_type='membership_access' and d.metadata->>'kind'='membership_activation'))
 left join public.works w on w.id=e.work_id
 left join public.reader_member_unlock_ledger ml on ml.id::text=d.metadata->'economic_benefit_v1'->>'allowance_id'
  and ml.user_id=d.user_id and ml.amount>0 and ml.source='membership_activation' and ml.metadata->'economic_funding_v1'=jsonb_build_object('ledger','at','debit_id',d.id)
 union all
 select e.id,d.id,'member',e.entitlement_type,e.work_id,coalesce(to_jsonb(w)->>'title',e.work_id::text),
  e.is_active,d.full,null::uuid,0::bigint,e.starts_at,e.expires_at
 from member_debits d join public.reader_entitlements e on e.id::text=d.metadata->'economic_benefit_v1'->>'entitlement_id' and e.user_id=d.user_id
  and e.metadata->'economic_funding_v1'=jsonb_build_object('ledger','member','debit_id',d.id)
  and e.entitlement_type='online_read' left join public.works w on w.id=e.work_id
$fn$;

create function public.artales_read_withdrawal_economics(p_actor uuid,p_case uuid)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $fn$
declare c public.artales_customer_cases%rowtype; h artales_legal_private.withdrawal_holds%rowtype; resolution text; rights jsonb; decisions jsonb;
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 select * into c from public.artales_customer_cases where id=p_case and category='refund';
 if not found then raise exception 'invalid_case';end if;
 select * into h from artales_legal_private.withdrawal_holds where order_id=c.order_id;
 if not found then return jsonb_build_object('code','review_only','order_id',c.order_id);end if;
 if h.case_id<>c.id or h.user_id<>c.user_id then return jsonb_build_object('code','other_case','case_id',h.case_id);end if;
 select kind into resolution from artales_legal_private.withdrawal_decisions where order_id=h.order_id and kind in ('release','reverse');
 select coalesce(jsonb_agg(to_jsonb(r) order by r.entitlement_type,r.entitlement_id),'[]') into rights from artales_legal_private.withdrawal_rights(h.order_id) r;
 select coalesce(jsonb_agg(to_jsonb(d) order by d.recorded_at,d.id),'[]') into decisions from artales_legal_private.withdrawal_decisions d where d.order_id=h.order_id;
 return jsonb_build_object('code','registered','order_id',h.order_id,'emission_id',h.emission_id,'issued',h.issued,'reserved_at',h.quantity,
  'held',case when resolution is null then h.quantity else 0 end,'consumed_at_registration',h.issued-h.quantity,'resolution',resolution,
  'rights',rights,'decisions',decisions,'available',artales_legal_private.withdrawal_available_at(c.user_id));
end;$fn$;

create function public.artales_reserve_withdrawal_manually(p_actor uuid,p_case uuid,p_attested boolean)
returns text language plpgsql security invoker set search_path=pg_catalog as $fn$
begin
 if p_attested is distinct from true or not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 return artales_legal_private.reserve_withdrawal(p_case,p_actor,null);
end;$fn$;

-- Every action uses the case revision, verified order, same wallet lock and
-- immutable request identity. No refund is transmitted or inferred.
create function public.artales_decide_withdrawal(p_actor uuid,p_case uuid,p_request uuid,p_revision integer,p_kind text,p_entitlement uuid,p_funding uuid,p_ledger text,p_note text,p_attested boolean)
returns uuid language plpgsql security invoker set search_path=pg_catalog set application_name='artales_withdrawal_decide' as $fn$
declare c public.artales_customer_cases%rowtype; h artales_legal_private.withdrawal_holds%rowtype; d artales_legal_private.withdrawal_decisions%rowtype;
 r record; e public.reader_entitlements%rowtype; at_qty bigint:=0; at_id uuid; member_qty bigint:=0; member_id uuid; allowance uuid;
begin
 if p_request is null or p_attested is distinct from true or p_kind is null or p_kind not in ('release','reverse','revoke')
  or p_note is null or length(btrim(p_note)) not between 1 and 2000
  or (p_kind='revoke' and (p_entitlement is null or p_funding is null or p_ledger is null or p_ledger not in ('at','member')))
  or (p_kind<>'revoke' and (p_entitlement is not null or p_funding is not null or p_ledger is not null))
  then raise exception 'invalid_decision';end if;
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Withdrawal requires READ COMMITTED';end if;
 select * into c from public.artales_customer_cases where id=p_case and category='refund';
 if not found or c.order_id is null then raise exception 'invalid_case';end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-customer-case:'||c.user_id::text,0));
 select * into c from public.artales_customer_cases where id=p_case for update;
 if not found then raise exception 'invalid_case';end if;
 perform 1 from public.profiles where id=c.user_id for update;
 if not found then raise exception 'invalid_case';end if;
 perform 1 from public.orders where id=c.order_id and user_id=c.user_id for update;
 if not found then raise exception 'invalid_order';end if;
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 select * into h from artales_legal_private.withdrawal_holds where order_id=c.order_id and case_id=c.id and user_id=c.user_id;
 if not found then raise exception 'review_only';end if;
 select * into d from artales_legal_private.withdrawal_decisions where id=p_request;
 if found then
  if d.case_id=c.id and d.actor_id=p_actor and d.kind=p_kind and d.note=btrim(p_note) and d.entitlement_id is not distinct from p_entitlement
     and d.funding_debit_id is not distinct from p_funding and d.funding_ledger is not distinct from p_ledger then return d.id;end if;
  raise exception 'request_conflict';
 end if;
 if c.status='closed' or p_revision is distinct from c.revision then raise exception 'stale_case';end if;
 if p_kind in ('release','reverse') then
  if h.quantity<=0 or not artales_legal_private.withdrawal_hold_active(h.emission_id,h.user_id) then raise exception 'no_active_hold';end if;
  if artales_economic_private.emission_remaining(h.emission_id,h.user_id) is distinct from h.quantity then raise exception 'reservation_changed';end if;
  if p_kind='reverse' then at_qty:=h.quantity;at_id:=gen_random_uuid();end if;
 else
  select * into r from artales_legal_private.withdrawal_rights(h.order_id) where entitlement_id=p_entitlement and funding_debit=p_funding and funding_ledger=p_ledger;
  if not found or r.is_active is distinct from true or r.fully_attributable is distinct from true or r.allowance_remaining is null or r.allowance_remaining<0 then raise exception 'right_not_proven';end if;
  select * into e from public.reader_entitlements where id=p_entitlement and user_id=c.user_id for update;
  if not found or e.is_active is distinct from true or e.metadata->'economic_funding_v1' is distinct from jsonb_build_object('ledger',p_ledger,'debit_id',p_funding)
    then raise exception 'right_changed';end if;
  if r.entitlement_type='membership_access' and r.allowance_remaining>0 then
    allowance:=r.allowance_id;member_qty:=r.allowance_remaining;member_id:=gen_random_uuid();
  end if;
 end if;
 insert into artales_legal_private.withdrawal_decisions(id,order_id,case_id,user_id,actor_id,kind,note,entitlement_id,funding_debit_id,funding_ledger,at_quantity,at_reversal_id,allowance_id,member_quantity,member_reversal_id)
 values(p_request,h.order_id,c.id,c.user_id,p_actor,p_kind,btrim(p_note),p_entitlement,p_funding,p_ledger,at_qty,at_id,allowance,member_qty,member_id);
 if p_kind='reverse' then
  insert into public.reader_credit_ledger(id,user_id,credit_type,amount,source,note,metadata)
  values(at_id,c.user_id,'at_credit',-at_qty,'admin_adjustment','Withdrawal credit reversal',jsonb_build_object('withdrawal_action_id',p_request,'order_id',h.order_id,'reversed_emission_id',h.emission_id));
 elsif p_kind='revoke' then
  if member_qty>0 then
   insert into public.reader_member_unlock_ledger(id,user_id,amount,source,note,metadata)
   values(member_id,c.user_id,-member_qty,'admin_adjustment','Withdrawal member allowance reversal',jsonb_build_object('withdrawal_action_id',p_request,'withdrawal_member_emission_id',allowance));
  end if;
  update public.reader_entitlements set is_active=false,updated_at=clock_timestamp() where id=p_entitlement;
 end if;
 update public.artales_customer_cases set revision=revision+1,updated_at=clock_timestamp() where id=c.id;
 return p_request;
end;$fn$;

-- No half-completed decision can commit, including manual allowance correction.
create function artales_legal_private.verify_withdrawal_decision()
returns trigger language plpgsql security invoker set search_path=pg_catalog as $fn$
begin
 if new.kind='reverse' and not exists(select 1 from public.reader_credit_ledger l join artales_legal_private.withdrawal_holds h on h.order_id=new.order_id
   join artales_economic_private.at_allocations a on a.debit_id=l.id and a.emission_id=h.emission_id and a.user_id=new.user_id and a.quantity=new.at_quantity
   where l.id=new.at_reversal_id and l.user_id=new.user_id and l.amount=-new.at_quantity and l.metadata->>'withdrawal_action_id'=new.id::text)
   then raise exception 'Withdrawal debit missing' using errcode='23514';end if;
 if new.kind='revoke' and not exists(select 1 from public.reader_entitlements e where e.id=new.entitlement_id and e.user_id=new.user_id and not e.is_active
   and e.metadata->'economic_funding_v1'=jsonb_build_object('ledger',new.funding_ledger,'debit_id',new.funding_debit_id))
   then raise exception 'Withdrawal revocation missing' using errcode='23514';end if;
 if new.member_quantity>0 and not exists(select 1 from public.reader_member_unlock_ledger l join artales_economic_private.member_allocations a
   on a.debit_id=l.id and a.emission_id=new.allowance_id and a.user_id=new.user_id and a.quantity=new.member_quantity
   where l.id=new.member_reversal_id and l.user_id=new.user_id and l.amount=-new.member_quantity and l.metadata->>'withdrawal_action_id'=new.id::text)
   then raise exception 'Withdrawal allowance debit missing' using errcode='23514';end if;
 return null;
end;$fn$;
create constraint trigger withdrawal_decision_integrity after insert on artales_legal_private.withdrawal_decisions deferrable initially deferred for each row execute function artales_legal_private.verify_withdrawal_decision();

revoke execute on function artales_legal_private.withdrawal_hold_active(uuid,uuid),artales_legal_private.withdrawal_held_total(uuid),artales_legal_private.withdrawal_available_at(uuid),artales_legal_private.reserve_withdrawal(uuid,uuid,uuid),artales_legal_private.reserve_linked_withdrawal(),artales_legal_private.guard_withdrawal_evidence(),artales_legal_private.prevent_close_held_withdrawal(),artales_legal_private.withdrawal_rights(uuid),public.artales_read_withdrawal_economics(uuid,uuid),public.artales_reserve_withdrawal_manually(uuid,uuid,boolean),public.artales_decide_withdrawal(uuid,uuid,uuid,integer,text,uuid,uuid,text,text,boolean),artales_legal_private.verify_withdrawal_decision() from public,anon,authenticated,service_role;
grant execute on function artales_legal_private.withdrawal_hold_active(uuid,uuid),artales_legal_private.withdrawal_held_total(uuid),artales_legal_private.withdrawal_available_at(uuid),artales_legal_private.reserve_withdrawal(uuid,uuid,uuid),artales_legal_private.withdrawal_rights(uuid),public.artales_read_withdrawal_economics(uuid,uuid),public.artales_reserve_withdrawal_manually(uuid,uuid,boolean),public.artales_decide_withdrawal(uuid,uuid,uuid,integer,text,uuid,uuid,text,text,boolean) to service_role;
END;$withdrawal_settlement_atomic$;
