-- C1b isolated candidate: not a canonical migration.
-- A case is an internal decision/evidence, never evidence of cash refund.
create table public.artales_economic_correction_cases (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique,
  actor_id uuid not null,
  reason text not null check(reason in ('fraud','customer_withdrawal','payment_failure','admin_error')),
  outcome text not null check(outcome in ('internal_corrected','review_required')),
  review_reason text,
  emission_id uuid,
  reversal_id uuid unique,
  reversed_at_credit integer not null default 0 check(reversed_at_credit>=0),
  created_at timestamptz not null default clock_timestamp(),
  check((outcome='internal_corrected' and review_reason is null and emission_id is not null and reversal_id is not null and reversed_at_credit>0)
     or (outcome='review_required' and review_reason is not null and reversal_id is null and reversed_at_credit=0))
);
-- IDs are retained evidence, not cascading references. Retention and anonymization
-- rules must be approved before live commercial use. No personal notes here.
alter table public.artales_economic_correction_cases enable row level security;
revoke all on public.artales_economic_correction_cases from public,anon,authenticated,service_role;
grant select,insert on public.artales_economic_correction_cases to service_role;
create unique index artales_emission_reversal_uidx
  on public.reader_credit_ledger((metadata->>'reversed_emission_id'))
  where credit_type='at_credit' and source='admin_adjustment' and metadata ? 'reversed_emission_id';

-- Preserve A1 customer semantics and extend the same persistence boundary to
-- ALL AT insertions, including administrative reversals and positive emissions.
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
      ) then raise exception 'AT correction requires original emission case' using errcode='23514'; end if;
    elsif new.source not in ('credit_spend','contribution') then
      raise exception 'Unrecognized negative AT operation' using errcode='23514';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_customer_credit_debit() from public,anon,authenticated,service_role;

-- No rewriting of balance/provenance facts. Preserve related_work_id FK SET NULL
-- and account-deletion cascade for separate retention/privacy review.
create function public.artales_guard_at_ledger_update()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if (old.credit_type='at_credit' or new.credit_type='at_credit') and
     row(new.id,new.user_id,new.credit_type,new.amount,new.source,new.created_at,new.metadata)
       is distinct from row(old.id,old.user_id,old.credit_type,old.amount,old.source,old.created_at,old.metadata)
  then raise exception 'AT ledger facts are immutable' using errcode='23514'; end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_at_ledger_update() from public,anon,authenticated,service_role;
create trigger artales_at_ledger_update_guard before update on public.reader_credit_ledger
for each row execute function public.artales_guard_at_ledger_update();
revoke delete on public.reader_credit_ledger from public,anon,authenticated,service_role;

create function public.artales_open_economic_correction(p_order_id uuid,p_actor_id uuid,p_reason text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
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
  select * into v_case from public.artales_economic_correction_cases where order_id=p_order_id;
  if found then
    if v_order.metadata->>'economic_correction_case_id' is distinct from v_case.id::text then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if v_case.reason<>p_reason then return jsonb_build_object('ok',false,'code','correction_reason_conflict'); end if;
  else
    if v_order.metadata ? 'economic_correction_case_id' then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    if v_order.status not in ('paid','fulfilled','refunded')
      or v_order.payment_status not in ('paid','refunded','partially_refunded') then
      return jsonb_build_object('ok',false,'code','invalid_order_state');
    end if;
    -- Customer withdrawal is recorded only; C3 must establish entitlement and
    -- refund policy. Nonfraud failure likewise needs a choice to settle.
    if p_reason='customer_withdrawal' then v_reason:='withdrawal_policy_review';
    elsif p_reason='payment_failure' then v_reason:='replacement_payment_or_unwind_review';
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
        -- Prior to C2 allocations, only an entirely debit-free wallet history
        -- proves this batch was never spent. Replenishment is NOT proof.
        if exists(select 1 from public.reader_credit_ledger where user_id=v_user_id and credit_type='at_credit' and amount<0)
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
revoke execute on function public.artales_open_economic_correction(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.artales_open_economic_correction(uuid,uuid,text) to service_role;
do $$
declare f regprocedure:='public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure;
begin
  if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
     or not has_function_privilege('service_role',f,'execute')
     or has_table_privilege('anon','public.artales_economic_correction_cases','select')
     or has_table_privilege('authenticated','public.artales_economic_correction_cases','select')
     or has_table_privilege('service_role','public.artales_economic_correction_cases','update')
     or has_table_privilege('service_role','public.artales_economic_correction_cases','delete')
     or has_table_privilege('service_role','public.reader_credit_ledger','delete') then
    raise exception 'Unexpected C1b effective privileges';
  end if;
end;
$$;
