-- Synthetic closed legacy order, purchase issuance and one prior debit.
-- Models the relevant history shape without copying any customer data.
insert into public.purchase_intents(id,user_id,status,source_context,metadata) values
 ('c1400000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000002','converted','manual_qr_credit_topup',
 '{"checkout_method":"manual_qr","order_id":"c1400000-0000-4000-8000-000000000002"}');
insert into public.orders(id,user_id,provider,provider_session_id,status,payment_status,currency,subtotal_amount_cents,total_amount_cents,paid_at,fulfilled_at,metadata) values
 ('c1400000-0000-4000-8000-000000000002','c1000000-0000-4000-8000-000000000002','manual_qr','c1400000-0000-4000-8000-000000000001','fulfilled','paid','EUR',500,500,now(),now(),
 '{"checkout_kind":"credit_topup","checkout_method":"manual_qr","credit_amount":5,"manual_qr_reference":"0000000010","manual_qr_message":"Synthetic legacy"}');
insert into public.order_items(order_id,product_type,title,unit_amount_cents,total_amount_cents,currency,fulfillment_status,metadata) values
 ('c1400000-0000-4000-8000-000000000002','credit_topup','Synthetic legacy',500,500,'EUR','fulfilled',
 '{"checkout_kind":"credit_topup","credit_amount":5}');
insert into public.reader_credit_ledger(id,user_id,credit_type,amount,source,metadata) values
 ('c1400000-0000-4000-8000-000000000003','c1000000-0000-4000-8000-000000000002','at_credit',5,'purchase',
 '{"order_id":"c1400000-0000-4000-8000-000000000002","payment_method":"manual_qr"}');
insert into public.reader_credit_ledger(user_id,credit_type,amount,source) values
 ('c1000000-0000-4000-8000-000000000002','at_credit',-2,'contribution');
