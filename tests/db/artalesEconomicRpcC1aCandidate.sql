-- C1a.1 candidate only: disposable PostgreSQL fixture, NOT a production migration.
-- Retain the existing order and AT ledger. A purchase ledger UUID identifies an emission.
create unique index artales_verified_provider_payment_uidx
  on public.orders(provider, provider_payment_id)
  where provider is not null and provider_payment_id is not null;
create unique index artales_order_at_issuance_uidx
  on public.reader_credit_ledger((metadata->>'order_id'))
  where credit_type='at_credit' and source='purchase' and metadata ? 'order_id';

create function public.artales_fulfill_verified_payment(
  p_order_id uuid, p_provider text, p_payment_id text,
  p_amount_cents integer, p_currency text, p_actor_id uuid
)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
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
  if v_constraint='artales_verified_provider_payment_uidx' then
    return jsonb_build_object('ok',false,'code','payment_identity_conflict');
  elsif v_constraint='artales_order_at_issuance_uidx' then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  raise;
end;
$$;
revoke execute on function public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)
  from public,anon,authenticated;
grant execute on function public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)
  to service_role;
do $$
declare f regprocedure:='public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)'::regprocedure;
begin
  if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
     or not has_function_privilege('service_role',f,'execute') then
    raise exception 'Unexpected effective C1a function permissions';
  end if;
end;
$$;
