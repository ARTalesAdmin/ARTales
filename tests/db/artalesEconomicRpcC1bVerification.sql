-- C1b only, after existing A1 compatibility regression (which intentionally
-- demonstrated legacy negative adjustments BEFORE this new guard).
insert into public.profiles(id,role,is_active) values
 ('c1100000-0000-4000-8000-000000000001','reader',true),
 ('c1100000-0000-4000-8000-000000000002','reader',true),
 ('c1100000-0000-4000-8000-000000000003','reader',true);
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
 u uuid:='c1100000-0000-4000-8000-000000000001';
 spent uuid:='c1100000-0000-4000-8000-000000000002';
 o uuid; o2 uuid; r jsonb; original jsonb; e uuid;
begin
  r:=public.artales_create_manual_qr_order(u,'correction-unspent','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','correction-proof',500,'EUR',a);
  e:=(r->>'emission_id')::uuid;
  insert into public.reader_credit_ledger(user_id,amount,source) values(u,7,'promo');
  r:=public.artales_open_economic_correction(o,u,'fraud');
  if r->>'code' is distinct from 'invalid_actor' then raise exception 'Reader correction accepted: %',r; end if;
  r:=public.artales_open_economic_correction(o,a,'');
  if r->>'code' is distinct from 'invalid_correction_reason' then raise exception 'Missing reason accepted'; end if;
  original:=public.artales_open_economic_correction(o,a,'fraud');
  if original->>'code' is distinct from 'internal_corrected'
    or original->>'external_refund' is distinct from 'not_performed'
    or original->>'reversed_at_credit' is distinct from '5'
    or original->>'emission_id' is distinct from e::text
    or (select sum(amount) from public.reader_credit_ledger where user_id=u and credit_type='at_credit')<>7
    or not exists(select 1 from public.reader_credit_ledger where id=e and amount=5)
    or not exists(select 1 from public.reader_credit_ledger where id=(original->>'reversal_id')::uuid and amount=-5
       and metadata->>'reversed_emission_id'=e::text)
    or not exists(select 1 from public.orders where id=o and status='fulfilled' and payment_status='paid' and metadata->>'economic_correction_case_id'=original->>'case_id')
    then raise exception 'Correction did not preserve original facts: %',original; end if;
  r:=public.artales_open_economic_correction(o,a,'fraud');
  if r is distinct from original then raise exception 'Correction replay changed'; end if;
  r:=public.artales_open_economic_correction(o,a,'admin_error');
  if r->>'code' is distinct from 'correction_reason_conflict' then raise exception 'Conflicting reason accepted'; end if;
  begin
    insert into public.reader_credit_ledger(user_id,amount,source) values(u,-8,'admin_adjustment');
    raise exception 'Administrative overdraft accepted';
  exception when check_violation then
    if sqlerrm<>'Insufficient balance for AT correction' then raise; end if;
  end;
  begin
    insert into public.reader_credit_ledger(user_id,amount,source) values(u,-1,'admin_adjustment');
    raise exception 'Unattributed correction accepted';
  exception when check_violation then
    if sqlerrm<>'AT correction requires original emission case' then raise; end if;
  end;
  begin
    update public.reader_credit_ledger set amount=1 where id=e;
    raise exception 'Historical emission rewritten';
  exception when check_violation then
    if sqlerrm<>'AT ledger facts are immutable' then raise; end if;
  end;
  begin
    delete from public.reader_credit_ledger where id=e;
    raise exception 'Historical emission deletion allowed';
  exception when insufficient_privilege then null;
  end;
  r:=public.artales_create_manual_qr_order(spent,'correction-spent','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o2:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o2,'manual_qr','correction-proof-spent',500,'EUR',a);
  insert into public.reader_credit_ledger(user_id,amount,source) values(spent,-3,'contribution'),(spent,10,'promo');
  original:=public.artales_open_economic_correction(o2,a,'admin_error');
  if original->>'code' is distinct from 'review_required' or original->>'review_reason' is distinct from 'allocation_or_consumption_review'
     or original->>'reversed_at_credit' is distinct from '0'
     or (select sum(amount) from public.reader_credit_ledger where user_id=spent and credit_type='at_credit')<>12
     then raise exception 'Unrelated replenishment incorrectly reversed: %',original; end if;
  if public.artales_open_economic_correction(o2,a,'admin_error') is distinct from original then raise exception 'Review replay changed'; end if;
  r:=public.artales_open_economic_correction('c2000000-0000-4000-8000-000000000009',a,'fraud');
  if r->>'code' is distinct from 'review_required' or r->>'review_reason' is distinct from 'unproven_payment_or_fulfillment'
    then raise exception 'Legacy correction guessed: %',r; end if;
  raise notice 'PASS: original emission, unrelated funds, no negative AT, no rewriting, reason/replay, ambiguous history';
end;
$$;
reset role;
-- Inject error at debit insert after case insert; case and debit must both roll back.
create function public.ci_reject_at_correction() returns trigger language plpgsql as $$
begin
  if new.user_id='c1100000-0000-4000-8000-000000000003' and new.source='admin_adjustment' then
    raise exception 'CI correction write failure' using errcode='23514';
  end if;
  return new;
end;
$$;
create trigger ci_reject_at_correction before insert on public.reader_credit_ledger for each row execute function public.ci_reject_at_correction();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001'; u uuid:='c1100000-0000-4000-8000-000000000003'; o uuid; r jsonb;
begin
  r:=public.artales_create_manual_qr_order(u,'correction-rollback','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','correction-proof-rollback',500,'EUR',a);
  begin
    perform public.artales_open_economic_correction(o,a,'fraud');
    raise exception 'Expected correction failure';
  exception when check_violation then
    if sqlerrm<>'CI correction write failure' then raise; end if;
  end;
  if exists(select 1 from public.artales_economic_correction_cases where order_id=o)
     or exists(select 1 from public.orders where id=o and metadata ? 'economic_correction_case_id')
     or (select sum(amount) from public.reader_credit_ledger where user_id=u)<>5 then
    raise exception 'Partial correction survived';
  end if;
end;
$$;
reset role;
drop trigger ci_reject_at_correction on public.reader_credit_ledger;
drop function public.ci_reject_at_correction();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001'; o uuid; r jsonb;
begin
  select id into o from public.orders where metadata->>'idempotency_key'='correction-rollback';
  r:=public.artales_open_economic_correction(o,a,'fraud');
  if r->>'code' is distinct from 'internal_corrected' then raise exception 'Retry failed: %',r; end if;
  raise notice 'PASS: correction rollback and safe retry';
end;
$$;
reset role;

-- A dispute about a paid but not fulfilled order must prevent a new issuance.
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001'; u uuid:='c1100000-0000-4000-8000-000000000002'; o uuid; r jsonb;
begin
  r:=public.artales_create_manual_qr_order(u,'correction-paid-pending','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  update public.orders set status='paid',payment_status='paid',paid_at=clock_timestamp() where id=o;
  r:=public.artales_open_economic_correction(o,a,'payment_failure');
  if r->>'code' is distinct from 'review_required'
    or r->>'review_reason' is distinct from 'replacement_payment_or_unwind_review' then raise exception 'Missing review case'; end if;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','correction-disputed-proof',500,'EUR',a);
  if r->>'code' is distinct from 'reconciliation_required'
    or exists(select 1 from public.reader_credit_ledger where metadata->>'order_id'=o::text)
    or not exists(select 1 from public.orders where id=o and status='paid' and payment_status='paid') then
    raise exception 'Disputed order was settled: %',r;
  end if;
  raise notice 'PASS: correction case fences paid/unfulfilled order without altering payment fact';
end;
$$;
reset role;
