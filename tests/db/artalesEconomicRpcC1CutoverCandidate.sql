-- Disposable C1 cutover candidate; NOT a canonical production migration.
-- Fence stale direct QR writers. The service role remains trusted: this
-- function-scoped application_name is not an authentication boundary and is not
-- protection against arbitrary privileged SQL. No custom GUC or extra privilege.
-- PostgreSQL restores the previous application_name on function exit, including errors.
alter function public.artales_create_manual_qr_order(uuid,text,text,text,text,text,text,integer,integer,integer,text)
  set application_name = 'artales_c1_qr_rpc_scope';
alter function public.artales_manual_qr_pending_action(uuid,uuid,text)
  set application_name = 'artales_c1_qr_rpc_scope';
alter function public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)
  set application_name = 'artales_c1_qr_rpc_scope';
alter function public.artales_open_economic_correction(uuid,uuid,text)
  set application_name = 'artales_c1_qr_rpc_scope';

create function public.artales_guard_qr_economic_write()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare v_qr boolean := false;
begin
  if current_user='service_role' and current_setting('application_name',true)='artales_c1_qr_rpc_scope' then return new; end if;
  if tg_table_name='orders' then
    v_qr:=new.provider='manual_qr';
    if tg_op='UPDATE' then v_qr:=coalesce(v_qr,false) or coalesce(old.provider='manual_qr',false); end if;
  elsif tg_table_name='order_items' then
    v_qr:=exists(select 1 from public.orders where id=new.order_id and provider='manual_qr');
    if tg_op='UPDATE' then
      v_qr:=v_qr or exists(select 1 from public.orders where id=old.order_id and provider='manual_qr');
    end if;
  elsif tg_table_name='purchase_intents' then
    v_qr:=new.source_context in ('manual_qr_credit_topup','manual_qr_support')
       or coalesce(new.metadata->>'checkout_method'='manual_qr',false);
    if tg_op='UPDATE' then
      v_qr:=coalesce(v_qr,false) or old.source_context in ('manual_qr_credit_topup','manual_qr_support')
       or coalesce(old.metadata->>'checkout_method'='manual_qr',false);
    end if;
  elsif tg_table_name='reader_credit_ledger' then
    v_qr:=new.credit_type='at_credit' and new.source='purchase' and
      (coalesce(new.metadata->>'payment_method'='manual_qr',false)
       or exists(select 1 from public.orders where id::text=new.metadata->>'order_id' and provider='manual_qr'));
  else
    raise exception 'Unexpected QR write guard relation' using errcode='23514';
  end if;
  if v_qr then raise exception 'QR economic write requires canonical RPC' using errcode='23514'; end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_qr_economic_write() from public,anon,authenticated,service_role;

-- Scope to economic columns, not unrelated FK SET NULL or account lifecycle.
-- Existing A1/C1b restrictions on credit ledger updates/deletes stay intact.
create trigger artales_qr_order_write_guard
before insert or update of provider,provider_session_id,provider_payment_id,status,payment_status,currency,
  subtotal_amount_cents,discount_amount_cents,total_amount_cents,paid_at,fulfilled_at,cancelled_at,metadata
on public.orders for each row execute function public.artales_guard_qr_economic_write();
create trigger artales_qr_item_write_guard
before insert or update of order_id,product_type,title,quantity,unit_amount_cents,total_amount_cents,
  currency,entitlement_type,fulfillment_status,metadata
on public.order_items for each row execute function public.artales_guard_qr_economic_write();
create trigger artales_qr_intent_write_guard
before insert or update of status,source_context,user_role,metadata
on public.purchase_intents for each row execute function public.artales_guard_qr_economic_write();
create trigger artales_qr_purchase_write_guard
before insert on public.reader_credit_ledger for each row execute function public.artales_guard_qr_economic_write();
