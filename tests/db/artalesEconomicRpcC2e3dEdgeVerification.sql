-- Synthetic only: genuine zero remainder and role change after paid grant.
-- Dedicated fixtures for independent concurrent commands below.
insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values
 ('c5920000-0000-4000-8000-000000000001','reader',true,now(),'ci-loss-zero@example.invalid','cs'),
 ('c5920000-0000-4000-8000-000000000002','reader',true,now(),'ci-loss-race@example.invalid','en'),
 ('c5920000-0000-4000-8000-000000000003','reader',true,now(),'ci-loss-dismiss-race@example.invalid','en'),
 ('c5920000-0000-4000-8000-000000000004','reader',true,now(),'ci-loss-stale@example.invalid','en');
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid;o uuid;c uuid;d uuid;e uuid;r jsonb;cost int;
 s timestamptz:=clock_timestamp()-interval '31 days';t timestamptz:=s+interval '30 days';
begin
 for u in select id from public.profiles where id in('c5920000-0000-4000-8000-000000000001','c5920000-0000-4000-8000-000000000002','c5920000-0000-4000-8000-000000000003','c5920000-0000-4000-8000-000000000004') order by id loop
   d:=gen_random_uuid();e:=gen_random_uuid();
   cost:=case when u='c5920000-0000-4000-8000-000000000004'::uuid then 4 else 5 end;
   r:=public.artales_create_manual_qr_order(u,'c2e3d-edge-'||u,'credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');o:=(r->>'order_id')::uuid;
   perform public.artales_fulfill_verified_payment(o,'manual_qr','c2e3d-edge-'||u,500,'EUR',a);
   insert into public.reader_credit_ledger(id,user_id,amount,source,metadata) values(d,u,-cost,'credit_spend',
    jsonb_build_object('kind','membership_activation','plan','library','starts_at',s,'expires_at',t,
     'economic_benefit_v1',jsonb_build_object('entitlement_id',e,'allowance_id',null),
     'economic_request',jsonb_build_object('member_unlocks',0,'price_at',cost,'tier','library')));
   insert into public.reader_entitlements(id,user_id,entitlement_type,source,starts_at,expires_at,metadata) values(e,u,'membership_access','subscription_monthly',s,t,
     jsonb_build_object('plan','library','price_at',cost,'member_unlocks',0,'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',d)));
   r:=public.artales_open_economic_correction(o,a,'payment_failure');c:=(r->>'case_id')::uuid;
   if c is null then raise exception 'Edge loss fixture failed: %',r; end if;
 end loop;
end;
$$;
reset role;
-- Test historical purchase of a customer subsequently appointed editor.
update public.profiles set role='editor' where id='c5920000-0000-4000-8000-000000000001';
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';u uuid:='c5920000-0000-4000-8000-000000000001';
 c uuid;q jsonb;r jsonb;g jsonb;ledger jsonb;digest text;
begin
 select x.id into strict c from public.artales_economic_correction_cases x join public.orders o on o.id=x.order_id where o.user_id=u;
 q:=public.artales_read_elapsed_membership_loss(a,c);digest:=q->'quote'->>'review_digest';
 if q->>'status' is distinct from 'eligible' or q->'quote'->>'accepted_at' is distinct from '5'
   or q->'quote'->>'removed_at' is distinct from '0' then raise exception 'Zero loss quote invalid: %',q; end if;
 select jsonb_agg(to_jsonb(x) order by x.id) into g from public.reader_entitlements x where user_id=u;
 select jsonb_agg(to_jsonb(x) order by x.id) into ledger from public.reader_credit_ledger x where user_id=u;
 begin
   insert into artales_economic_private.elapsed_membership_losses(case_id,actor_id,review_ref,review_attested,review_digest)
    values(c,a,'review-forged-digest',true,repeat('0',64));
   raise exception 'Forged direct review accepted';
 exception when check_violation then
   if sqlerrm<>'Elapsed membership loss review changed' then raise; end if;
 end;
 r:=public.artales_confirm_elapsed_membership_loss(a,c,'review-zero-editor',true,digest);
 if r->>'code' is distinct from 'commercial_loss_accepted' or r->'loss'->>'review_digest' is distinct from digest
   or exists(select 1 from public.artales_economic_correction_resolutions where case_id=c)
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_entitlements x where user_id=u) is distinct from g
   or (select jsonb_agg(to_jsonb(x) order by x.id) from public.reader_credit_ledger x where user_id=u) is distinct from ledger
   or public.artales_confirm_elapsed_membership_loss(a,c,'review-zero-editor',true,repeat('0',64))->>'code' is distinct from 'loss_conflict'
   or public.artales_dismiss_economic_correction(c,a,'review-zero-editor')->>'code' is distinct from 'resolution_conflict'
   then raise exception 'Zero remainder or editor closure failed: %',r; end if;
 -- A prior remainder reversal changes the evidence after the admin read.
 u:='c5920000-0000-4000-8000-000000000004';
 select x.id into strict c from public.artales_economic_correction_cases x join public.orders o on o.id=x.order_id where o.user_id=u;
 q:=public.artales_read_elapsed_membership_loss(a,c);digest:=q->'quote'->>'review_digest';
 r:=public.artales_settle_economic_correction(c,a,'remaining_reversed','review-before-loss',null,null,null);
 if r->>'code' is distinct from 'remaining_reversed' then raise exception 'Stale fixture reversal failed'; end if;
 if public.artales_confirm_elapsed_membership_loss(a,c,'review-stale-loss',true,digest)->>'code' is distinct from 'stale_review'
   or exists(select 1 from artales_economic_private.elapsed_membership_losses where case_id=c)
   then raise exception 'Stale review changed state'; end if;
 q:=public.artales_read_elapsed_membership_loss(a,c);
 if q->'quote'->>'review_digest' is not distinct from digest or q->'quote'->>'removed_at' is distinct from '0'
   or q->'quote'->>'previously_reversed_at' is distinct from '1' then raise exception 'Fresh review not updated'; end if;
 r:=public.artales_confirm_elapsed_membership_loss(a,c,'review-fresh-loss',true,q->'quote'->>'review_digest');
 if r->>'code' is distinct from 'commercial_loss_accepted' then raise exception 'Fresh review rejected: %',r; end if;
 raise notice 'PASS: elapsed loss exact stale-review fence, forged direct insert denial, zero remainder no ledger/resolution, editor account, fresh review and dismissal conflict';
end;
$$;
reset role;
