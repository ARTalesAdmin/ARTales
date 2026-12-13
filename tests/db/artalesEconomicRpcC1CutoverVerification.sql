-- Run after existing A1/C1 fixtures and tests; no production data.
begin;
insert into public.profiles(id,role,is_active) values
 ('c1300000-0000-4000-8000-000000000001','reader',true);
set local role service_role;
do $$
declare
  a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c1300000-0000-4000-8000-000000000001';
  o uuid; o2 uuid; r jsonb; x text;
  original_application_name text:=current_setting('application_name',true);
begin
  -- Canonical checkout still creates all three rows atomically.
  r:=public.artales_create_manual_qr_order(u,'cutover-checkout-1','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  if r->>'code' is distinct from 'order_created' then raise exception 'Canonical checkout failed: %',r; end if;
  o:=(r->>'order_id')::uuid;
  if current_setting('application_name',true) is distinct from original_application_name then raise exception 'Writer setting escaped RPC'; end if;
  -- Model the exact previous direct REST writes, under their actual role.
  foreach x in array array[
    format('insert into public.purchase_intents(user_id,status,source_context) values(%L,%L,%L)',u,'captured','manual_qr_credit_topup'),
    format('insert into public.orders(user_id,status,payment_status,provider) values(%L,%L,%L,%L)',u,'pending_payment','pending','manual_qr'),
    format('update public.orders set status=%L,payment_status=%L where id=%L','paid','paid',o),
    format('update public.orders set metadata=metadata||jsonb_build_object(%L,true) where id=%L','user_reported_paid_at',o),
    format('update public.order_items set fulfillment_status=%L where order_id=%L','fulfilled',o),
    format('update public.purchase_intents set status=%L where metadata->>%L=%L','cancelled','order_id',o),
    format('insert into public.reader_credit_ledger(user_id,credit_type,source,amount,metadata) values(%L,%L,%L,5,jsonb_build_object(%L,%L,%L,%L))',u,'at_credit','purchase','order_id',o,'payment_method','manual_qr')
  ] loop
    begin
      execute x;
      raise exception 'Stale direct QR writer unexpectedly succeeded';
    exception when check_violation then
      if sqlerrm<>'QR economic write requires canonical RPC' then raise; end if;
    end;
  end loop;
  if exists(select 1 from public.reader_credit_ledger where user_id=u) or
     not exists(select 1 from public.orders where id=o and status='pending_payment' and payment_status='pending')
  then raise exception 'Stale writes changed economic state'; end if;

  r:=public.artales_manual_qr_pending_action(o,u,'user_report');
  if r->>'code' is distinct from 'payment_reported' then raise exception 'Canonical report blocked: %',r; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','cutover-proof-1',500,'EUR',a);
  if r->>'code' is distinct from 'fulfilled' then raise exception 'Canonical fulfillment blocked: %',r; end if;
  if public.artales_fulfill_verified_payment(o,'manual_qr','cutover-proof-1',500,'EUR',a) is distinct from r
  then raise exception 'Canonical fulfillment replay changed'; end if;
  r:=public.artales_open_economic_correction(o,a,'admin_error');
  if r->>'code' is distinct from 'internal_corrected' then raise exception 'Canonical correction blocked: %',r; end if;
  if (select sum(amount) from public.reader_credit_ledger where user_id=u and credit_type='at_credit')<>0
  then raise exception 'Correction did not restore balance'; end if;

  r:=public.artales_create_manual_qr_order(u,'cutover-checkout-2','support','support_5','DE','sepa_qr','EUR',500,500,null,'Synthetic');
  o2:=(r->>'order_id')::uuid;
  r:=public.artales_manual_qr_pending_action(o2,u,'user_cancel');
  if r->>'code' is distinct from 'cancelled' then raise exception 'Canonical cancel blocked: %',r; end if;
  if current_setting('application_name',true) is distinct from original_application_name then raise exception 'Writer setting escaped RPC'; end if;
  -- Invalid calls must also restore the ordinary client application_name.
  r:=public.artales_manual_qr_pending_action(o2,u,'invalid-action');
  if r->>'code' is distinct from 'invalid_action' or current_setting('application_name',true) is distinct from original_application_name
  then raise exception 'Writer marker escaped rejected RPC'; end if;
  -- Existing non-QR interest tracking and ordinary AT operations are unaffected.
  insert into public.purchase_intents(user_id,status,source_context) values(u,'captured','checkout_coming_soon');
  insert into public.reader_credit_ledger(user_id,credit_type,source,amount) values(u,'at_credit','bonus',2);
  r:=public.artales_gift_reader_credit(u,1,'c1300000-0000-4000-8000-000000000002');
  if r->>'code' is distinct from 'credit_gifted' then raise exception 'Existing gift path blocked: %',r; end if;
  raise notice 'PASS: stale direct QR writes rejected; canonical checkout, report, fulfillment, replay, correction and cancellation preserved; non-QR paths remain available';
end;
$$;
reset role;
rollback;
