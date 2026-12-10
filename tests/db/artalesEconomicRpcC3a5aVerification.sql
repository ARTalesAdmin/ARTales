-- Runs after C3a.4c.1 synthetic edge fixtures (seller V2 effective).
do $$
begin
 if has_function_privilege('anon','public.artales_read_own_qr_contract_review(uuid,uuid)','execute')
 or has_function_privilege('authenticated','public.artales_read_own_qr_contract_review(uuid,uuid)','execute')
 or not has_function_privilege('service_role','public.artales_read_own_qr_contract_review(uuid,uuid)','execute')
 then raise exception 'QR review read authority mismatch'; end if;
 begin
   insert into artales_legal_private.merchant_versions(id,snapshot) values('ci-merchant-bad',
    '{"id":"ci-merchant-bad","brand":"Synthetic","legalName":null,"registrationNumber":"0","street":"Synthetic","postalCode":"0","city":"Test","countryCode":"CZ","email":"ci@example.invalid","phone":"0"}');
   raise exception 'Expected missing legal seller field denial';
 exception when check_violation then null; end;
end $$;
set role service_role;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002';other uuid:='c1000000-0000-4000-8000-000000000003';
 q artales_legal_private.qr_reviews%rowtype; c artales_legal_private.qr_confirmations%rowtype;
 r jsonb; before_count bigint; before_orders bigint;
begin
 select count(*) into before_count from artales_legal_private.qr_reviews;
 select count(*) into before_orders from public.orders;
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-v2';
 r:=public.artales_read_own_qr_contract_review(u,q.id);
 if r->>'code' is distinct from 'review_prepared' or r->'review' is distinct from artales_legal_private.qr_review_display(q.id)
    or r->'review'->'merchant'->>'id' is distinct from 'ci-merchant-v2' then raise exception 'Own prepared review read failed: %',r; end if;
 if public.artales_read_own_qr_contract_review(other,q.id)->>'code' is distinct from 'review_unavailable'
    or public.artales_read_own_qr_contract_review(null,q.id)->>'code' is distinct from 'review_unavailable'
    or public.artales_read_own_qr_contract_review(u,null)->>'code' is distinct from 'review_unavailable'
    then raise exception 'Cross-account/invalid review read leaked'; end if;
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-stale-doc';
 r:=public.artales_read_own_qr_contract_review(u,q.id);
 if r->>'code' is distinct from 'stale_review' then raise exception 'Superseded review is active: %',r; end if;
 select * into strict q from artales_legal_private.qr_reviews where request_key='legal-valid-one';
 select * into strict c from artales_legal_private.qr_confirmations where review_id=q.id;
 r:=public.artales_read_own_qr_contract_review(u,q.id);
 if r->>'code' is distinct from 'order_confirmed' or r->>'review_id' is distinct from q.id::text
    or r->>'review_digest' is distinct from q.review_digest or r->>'order_id' is distinct from c.order_id::text
    or r->>'evidence_id' is distinct from c.id::text
    or public.artales_read_own_qr_contract_review(other,q.id)->>'code' is distinct from 'review_unavailable'
    then raise exception 'Confirmed recovery failed: %',r; end if;
 if before_count<>(select count(*) from artales_legal_private.qr_reviews) or before_orders<>(select count(*) from public.orders)
    then raise exception 'Read changed review/order state'; end if;
 raise notice 'PASS: read-only owned review, confirmed retry after successor release, stale denial, no side effects';
end $$;
do $$
declare u uuid:='c1000000-0000-4000-8000-000000000002'; o uuid;
begin
 begin
   insert into public.orders(user_id,status,payment_status,provider,currency,total_amount_cents)
     values(u,'pending_payment','pending','ci-other-provider','EUR',500) returning id into o;
   update public.orders set provider='manual_qr' where id=o;
   set constraints all immediate;
   raise exception 'Expected QR provider-change denial';
 exception when check_violation then
   if sqlerrm<>'New QR order requires atomic legal evidence' then raise; end if;
 end;
 if exists(select 1 from public.orders where id=o) then raise exception 'Provider bypass left an order'; end if;
 raise notice 'PASS: non-QR to QR provider bypass denied';
end $$;
reset role;
