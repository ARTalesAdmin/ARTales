-- C2a: mixed legacy, FIFO, exact correction, all ledger writers and rollback.
set role service_role;
do $$
declare
  a uuid:='c1000000-0000-4000-8000-000000000001';
  u uuid:='c2200000-0000-4000-8000-000000000001';
  clean uuid:='c2200000-0000-4000-8000-000000000002';
  mem uuid:='c2200000-0000-4000-8000-000000000003';
  failuser uuid:='c2200000-0000-4000-8000-000000000004';
  oldid uuid:='c2210000-0000-4000-8000-000000000001';
  known uuid:='c2210000-0000-4000-8000-000000000004';
  e1 uuid; e2 uuid; e3 uuid; d uuid; o uuid; o2 uuid;
  r jsonb; prior jsonb;
begin
  if (select quantity from artales_economic_private.at_legacy_opening where user_id=u) is distinct from 8::bigint
     or artales_economic_private.emission_remaining(oldid,u) is not null
     or artales_economic_private.emission_remaining(known,clean) is distinct from 4::bigint
     or exists(select 1 from artales_economic_private.at_allocations) then
    raise exception 'Legacy opening was fabricated or misclassified';
  end if;
  -- New purchase is not charged for old consumption. Spending from old pool
  -- leaves exact new purchase reversible even though historical debit exists.
  r:=public.artales_create_manual_qr_order(u,'c2a-new-purchase','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o,'manual_qr','c2a-new-proof',500,'EUR',a);
  e1:=(r->>'emission_id')::uuid;
  if e1 is null then raise exception 'New issuance failed: %',r; end if;
  r:=public.artales_gift_reader_credit(u,3,'c2220000-0000-4000-8000-000000000001');
  if r->>'code' is distinct from 'credit_gifted' or artales_economic_private.emission_remaining(e1,u) is distinct from 5::bigint then
    raise exception 'Historical opening incorrectly assigned to new emission: %',r;
  end if;
  prior:=public.artales_open_economic_correction(o,a,'admin_error');
  if prior->>'code' is distinct from 'internal_corrected'
    or prior->>'external_refund' is distinct from 'not_performed'
    or not exists(select 1 from artales_economic_private.at_allocations where debit_id=(prior->>'reversal_id')::uuid and emission_id=e1 and quantity=5)
    or (select sum(amount) from public.reader_credit_ledger where user_id=u and credit_type='at_credit')<>5
    or public.artales_open_economic_correction(o,a,'admin_error') is distinct from prior
    then raise exception 'Exact emission reversal failed: %',prior; end if;
  -- Pool 5, followed by new purchase 5, then promo 7. A single debit of 8
  -- spans opening and purchase, preserving the later promo in full.
  r:=public.artales_create_manual_qr_order(u,'c2a-spent-purchase','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic');
  o2:=(r->>'order_id')::uuid;
  r:=public.artales_fulfill_verified_payment(o2,'manual_qr','c2a-spent-proof',500,'EUR',a);
  e2:=(r->>'emission_id')::uuid;
  insert into public.reader_credit_ledger(user_id,amount,source,created_at)
    values(u,7,'promo','2000-01-01') returning id into e3;
  r:=public.artales_gift_reader_credit(u,8,'c2220000-0000-4000-8000-000000000002');
  select id into d from public.reader_credit_ledger where user_id=u
    and metadata->>'economic_request_id'='c2220000-0000-4000-8000-000000000002';
  if r->>'code' is distinct from 'credit_gifted'
    or (select count(*) from artales_economic_private.at_allocations where debit_id=d)<>2
    or not exists(select 1 from artales_economic_private.at_allocations where debit_id=d and legacy_user_id=u and quantity=5)
    or not exists(select 1 from artales_economic_private.at_allocations where debit_id=d and emission_id=e2 and quantity=3)
    or artales_economic_private.emission_remaining(e2,u) is distinct from 2::bigint
    or artales_economic_private.emission_remaining(e3,u) is distinct from 7::bigint
    or artales_economic_private.emission_remaining(e2,clean) is not null
    then raise exception 'FIFO/mixed funding failed: %',r; end if;
  prior:=public.artales_open_economic_correction(o2,a,'fraud');
  if prior->>'code' is distinct from 'review_required'
    or prior->>'review_reason' is distinct from 'allocation_or_consumption_review'
    or (select sum(amount) from public.reader_credit_ledger where user_id=u and credit_type='at_credit')<>9
    then raise exception 'Spent batch wrongly reversed: %',prior; end if;
  -- An unchanged A1 online unlock uses the same allocation trigger.
  r:=public.use_at_credit_online_unlock(clean,'22222222-2222-4222-8222-222222222222');
  if r->>'code' is distinct from 'credit_unlock_used'
     or artales_economic_private.emission_remaining(known,clean) is distinct from 3::bigint then
    raise exception 'Online unlock allocation failed: %',r;
  end if;
  -- Membership (including replay) remains an ordinary AT debit.
  insert into public.reader_credit_ledger(user_id,amount,source) values(mem,5,'promo');
  r:=public.activate_reader_membership_with_credits(mem,'basic',2,2,0,false,'c2220000-0000-4000-8000-000000000003');
  if r->>'code' is distinct from 'activated'
    or public.activate_reader_membership_with_credits(mem,'basic',2,2,0,false,'c2220000-0000-4000-8000-000000000003') is distinct from r
    or (select coalesce(sum(quantity),0) from artales_economic_private.at_allocations where user_id=mem)<>2
    then raise exception 'Membership allocation or replay failed: %',r; end if;
  -- Rollback after the allocation trigger has executed must remove all evidence.
  insert into public.reader_credit_ledger(user_id,amount,source) values(failuser,3,'promo') returning id into e1;
  begin
    insert into public.reader_credit_ledger(user_id,amount,source) values(failuser,-2,'contribution') returning id into d;
    if not exists(select 1 from artales_economic_private.at_allocations where debit_id=d and quantity=2) then
      raise exception 'Missing allocation before rollback';
    end if;
    raise exception 'CI forced later failure' using errcode='23514';
  exception when check_violation then
    if sqlerrm<>'CI forced later failure' then raise; end if;
  end;
  if artales_economic_private.emission_remaining(e1,failuser) is distinct from 3::bigint
    or exists(select 1 from artales_economic_private.at_allocations where user_id=failuser)
    or (select sum(amount) from public.reader_credit_ledger where user_id=failuser)<>3
    then raise exception 'Partial allocation survived rollback'; end if;
  begin
    insert into artales_economic_private.at_allocations(debit_id,user_id,emission_id,quantity)
      values(d,failuser,e1,1);
    raise exception 'Direct service allocation write accepted';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS: C2a opening, FIFO, exact reversal, mixed funding, replay, unchanged unlock/membership, rollback and ACL';
end;
$$;
reset role;

-- Global accounting consistency: independent derivation, no historical debit
-- was retroactively linked. Each new allocation source/debit matches AT+user.
do $$
begin
  if exists(select 1 from artales_economic_private.at_allocations a
     join public.reader_credit_ledger d on d.id=a.debit_id
     left join public.reader_credit_ledger e on e.id=a.emission_id
     where d.user_id<>a.user_id or d.credit_type<>'at_credit' or d.amount>=0
       or (a.emission_id is not null and (e.user_id<>a.user_id or e.credit_type<>'at_credit' or e.amount<=0)))
    or exists(select 1 from artales_economic_private.at_allocations a
       join public.reader_credit_ledger d on d.id=a.debit_id
       group by a.debit_id,d.amount having sum(a.quantity)<>-(d.amount::bigint))
    or exists(select 1 from artales_economic_private.at_emissions b
       where artales_economic_private.emission_remaining(b.emission_id,b.user_id)<0)
    or exists(select 1 from artales_economic_private.at_legacy_opening l
       where l.quantity<(select coalesce(sum(a.quantity),0) from artales_economic_private.at_allocations a where a.legacy_user_id=l.user_id))
    or exists(
      select p.id from public.profiles p
      where coalesce((select sum(e.amount::numeric) from public.reader_credit_ledger e where e.user_id=p.id and e.credit_type='at_credit'),0)
      <> coalesce((select quantity from artales_economic_private.at_legacy_opening l where l.user_id=p.id),0)
       + coalesce((select sum(e.amount::numeric) from artales_economic_private.at_emissions b
          join public.reader_credit_ledger e on e.id=b.emission_id where b.user_id=p.id),0)
       - coalesce((select sum(a.quantity) from artales_economic_private.at_allocations a where a.user_id=p.id),0))
    then raise exception 'C2 allocation accounting mismatch'; end if;
  raise notice 'PASS: C2 independent global balance and allocation reconciliation';
end;
$$;
