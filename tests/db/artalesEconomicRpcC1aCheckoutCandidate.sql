-- C1a.2: disposable candidate only; not a production migration.
-- Price/country selection is owned by the authenticated server checkout adapter.
create unique index artales_qr_checkout_request_uidx
  on public.orders(user_id,(metadata->>'idempotency_key'))
  where provider='manual_qr' and nullif(metadata->>'idempotency_key','') is not null;
create unique index artales_qr_reference_uidx
  on public.orders((metadata->>'manual_qr_reference'))
  where provider='manual_qr' and nullif(metadata->>'manual_qr_reference','') is not null;

create function public.artales_create_manual_qr_order(
  p_user_id uuid,p_request_key text,p_kind text,p_package_code text,
  p_country text,p_rail text,p_currency text,p_amount_cents integer,
  p_base_eur_cents integer,p_credit_amount integer,p_title text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_role text;
  v_order public.orders%rowtype;
  v_order_id uuid;
  v_intent_id uuid;
  v_reference text;
  v_message text;
  v_terms jsonb;
  v_metadata jsonb;
  v_constraint text;
  v_attempt integer;
begin
  if p_user_id is null or p_request_key is null
    or length(p_request_key) not between 8 and 120 or p_request_key<>btrim(p_request_key)
    or p_kind is null or p_kind not in ('credit_topup','support')
    or p_package_code is null or p_package_code !~ '^[a-z0-9_]{1,80}$'
    or p_country is null or p_country !~ '^[A-Z]{2}$'
    or p_amount_cents is null or p_amount_cents<=0
    or p_base_eur_cents is null or p_base_eur_cents<=0
    or p_title is null or length(btrim(p_title)) not between 1 and 200
    or (p_kind='credit_topup' and (p_credit_amount is null or p_credit_amount<=0))
    or (p_kind='support' and p_credit_amount is not null)
    or (p_country='CZ' and (p_rail is distinct from 'cz_domestic_qr' or p_currency is distinct from 'CZK'))
    or (p_country<>'CZ' and (p_rail is distinct from 'sepa_qr' or p_currency is distinct from 'EUR'
          or p_amount_cents<>p_base_eur_cents)) then
    return jsonb_build_object('ok',false,'code','invalid_checkout_terms');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  select role::text into v_role from public.profiles where id=p_user_id and is_active for update;
  if not found then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
  v_terms:=jsonb_build_object('checkout_method','manual_qr','checkout_kind',p_kind,
      'idempotency_key',p_request_key,'package_code',p_package_code,
      'billing_country',p_country,'payment_rail',p_rail,
      'base_amount_eur_cents',p_base_eur_cents,'credit_amount',p_credit_amount);
  select * into v_order from public.orders where user_id=p_user_id and provider='manual_qr'
     and nullif(metadata->>'idempotency_key','') is not null
     and metadata->>'idempotency_key'=p_request_key for update;
  if found then
    if not (v_order.metadata @> v_terms)
      or v_order.currency is distinct from p_currency
      or v_order.total_amount_cents is distinct from p_amount_cents then
      return jsonb_build_object('ok',false,'code','request_conflict');
    end if;
    if nullif(v_order.metadata->>'manual_qr_reference','') is null
      or (select count(*) from public.order_items where order_id=v_order.id)<>1
      or not exists(select 1 from public.order_items where order_id=v_order.id
        and product_type=p_kind and currency=p_currency and total_amount_cents=p_amount_cents and quantity=1
        and metadata->>'package_code'=p_package_code
        and metadata->>'credit_amount' is not distinct from p_credit_amount::text)
      or not exists(select 1 from public.purchase_intents i where i.id::text=v_order.provider_session_id
        and i.user_id=p_user_id and i.metadata->>'order_id'=v_order.id::text and i.status='converted') then
      return jsonb_build_object('ok',false,'code','reconciliation_required');
    end if;
    -- The same request never opens a new order, even after payment or cancellation.
    return jsonb_build_object('ok',true,'code','order_created','order_id',v_order.id,'reused',true);
  end if;

  for v_attempt in 1..5 loop
    begin
      v_order_id:=gen_random_uuid();
      v_intent_id:=gen_random_uuid();
      v_reference:=lpad((floor(random()*9999999999+1)::bigint)::text,10,'0');
      v_message:=(case when p_kind='credit_topup' then 'ARTales kredit ' else 'ARTales podpora ' end)
        || upper(substr(replace(v_order_id::text,'-',''),1,10));
      v_metadata:=v_terms||jsonb_build_object('purchase_intent_id',v_intent_id,
        'tax_scope','eu_oss_launch_only','manual_qr_reference',v_reference,'manual_qr_message',v_message);
      insert into public.purchase_intents(id,user_id,status,source_context,user_role,metadata)
      values(v_intent_id,p_user_id,'converted',
        case when p_kind='credit_topup' then 'manual_qr_credit_topup' else 'manual_qr_support' end,
        v_role,v_terms||jsonb_build_object('order_id',v_order_id,'amount_cents',p_amount_cents,'currency',p_currency));
      insert into public.orders(id,user_id,status,payment_status,currency,subtotal_amount_cents,discount_amount_cents,
        total_amount_cents,provider,provider_session_id,metadata)
      values(v_order_id,p_user_id,'pending_payment','pending',p_currency,p_amount_cents,0,
        p_amount_cents,'manual_qr',v_intent_id::text,v_metadata);
      insert into public.order_items(order_id,product_type,title,quantity,unit_amount_cents,total_amount_cents,
        currency,fulfillment_status,metadata)
      values(v_order_id,p_kind,p_title,1,p_amount_cents,p_amount_cents,p_currency,
        case when p_kind='credit_topup' then 'manual_required' else 'not_ready' end,
        (v_terms-'idempotency_key')||jsonb_build_object('fulfillment_kind',case when p_kind='credit_topup' then 'credit_topup' else 'none' end));
      return jsonb_build_object('ok',true,'code','order_created','order_id',v_order_id,'reused',false);
    exception when unique_violation then
      get stacked diagnostics v_constraint=constraint_name;
      -- Entire attempt is rolled back, including intent. Retry reference only.
      if v_constraint='artales_qr_checkout_request_uidx' then
        return jsonb_build_object('ok',false,'code','request_conflict');
      elsif v_constraint<>'artales_qr_reference_uidx' then raise;
      end if;
    end;
  end loop;
  return jsonb_build_object('ok',false,'code','reference_unavailable');
end;
$$;

create function public.artales_manual_qr_pending_action(
  p_order_id uuid,p_actor_id uuid,p_action text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_user_id uuid;
  v_order public.orders%rowtype;
  v_actor_role text;
  v_now timestamptz;
  v_meta jsonb;
begin
  if p_order_id is null or p_actor_id is null or p_action is null
    or p_action not in ('user_report','user_cancel','admin_cancel_pending') then
    return jsonb_build_object('ok',false,'code','invalid_action');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  select user_id into v_user_id from public.orders where id=p_order_id and provider='manual_qr';
  if not found or v_user_id is null then return jsonb_build_object('ok',false,'code','order_not_found'); end if;
  if p_action<>'admin_cancel_pending' and p_actor_id<>v_user_id then
    return jsonb_build_object('ok',false,'code','order_not_found');
  end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  select role::text into v_actor_role from public.profiles where id=p_actor_id and is_active;
  if not found or (p_action='admin_cancel_pending' and v_actor_role<>'admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into v_order from public.orders where id=p_order_id and provider='manual_qr' for update;
  if not found or v_order.user_id is distinct from v_user_id then
    return jsonb_build_object('ok',false,'code','order_changed');
  end if;
  if v_order.status='cancelled' and v_order.payment_status='failed'
    and v_order.metadata->>'pending_cancel_action'=p_action
    and v_order.metadata->>'pending_cancel_actor'=p_actor_id::text then
    return jsonb_build_object('ok',true,'code','cancelled');
  end if;
  if v_order.status<>'pending_payment' or v_order.payment_status<>'pending'
    or v_order.provider_payment_id is not null or v_order.paid_at is not null
    or v_order.fulfilled_at is not null or v_order.cancelled_at is not null then
    return jsonb_build_object('ok',false,'code',case when p_action='admin_cancel_pending'
      and (v_order.payment_status='paid' or v_order.status='fulfilled') then 'reconciliation_required' else 'not_pending' end);
  end if;
  perform 1 from public.order_items where order_id=p_order_id for update;
  if (select count(*) from public.order_items where order_id=p_order_id)<>1
    or not exists(select 1 from public.order_items where order_id=p_order_id and fulfillment_status in ('not_ready','pending','manual_required'))
    or exists(select 1 from public.reader_credit_ledger where source='purchase' and credit_type='at_credit' and metadata->>'order_id'=p_order_id::text) then
    return jsonb_build_object('ok',false,'code','reconciliation_required');
  end if;
  v_now:=clock_timestamp();
  if p_action='user_report' then
    if nullif(v_order.metadata->>'user_reported_paid_at','') is null then
      update public.orders set metadata=metadata||jsonb_build_object('user_reported_paid_at',v_now),updated_at=v_now
        where id=p_order_id;
    end if;
    return jsonb_build_object('ok',true,'code','payment_reported');
  end if;
  v_meta:=jsonb_build_object('pending_cancel_action',p_action,'pending_cancel_actor',p_actor_id,
     'cancellation_reason',case when p_action='user_cancel' then 'user_cancelled' else 'admin_cancelled_pending' end);
  if p_action='user_cancel' then v_meta:=v_meta||jsonb_build_object('user_cancelled_at',v_now);
  else v_meta:=v_meta||jsonb_build_object('manual_cancelled_at',v_now,'manual_cancelled_by_user_id',p_actor_id); end if;
  update public.order_items set fulfillment_status='failed',updated_at=v_now where order_id=p_order_id;
  update public.orders set status='cancelled',payment_status='failed',cancelled_at=v_now,
    metadata=metadata||v_meta,updated_at=v_now where id=p_order_id;
  return jsonb_build_object('ok',true,'code','cancelled');
end;
$$;
revoke execute on function public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)
  from public,anon,authenticated;
grant execute on function public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text) to service_role;
revoke execute on function public.artales_manual_qr_pending_action(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.artales_manual_qr_pending_action(uuid,uuid,text) to service_role;
do $$
declare f regprocedure;
begin
  foreach f in array array[
    'public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)'::regprocedure,
    'public.artales_manual_qr_pending_action(uuid,uuid,text)'::regprocedure
  ] loop
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
      or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected C1a.2 ACL: %',f; end if;
  end loop;
end;
$$;
