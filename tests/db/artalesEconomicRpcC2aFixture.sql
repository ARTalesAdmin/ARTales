-- Synthetic data only. A1 deliberately demonstrated a negative legacy
-- adjustment before C1b. The C2 workflow first proves cutover rejects it.
-- Restore only that known synthetic test wallet with a new positive fixture
-- entry; never repair or reproduce this operation in production.
do $$
begin
  if (select sum(amount) from public.reader_credit_ledger
      where user_id='15151515-1515-4515-8515-151515151515' and credit_type='at_credit') is distinct from -1::bigint then
    raise exception 'Expected A1 synthetic negative fixture missing';
  end if;
end;
$$;
insert into public.reader_credit_ledger(user_id,amount,source,note)
values('15151515-1515-4515-8515-151515151515',1,'promo','CI fixture only');
insert into public.profiles(id,role,is_active) values
 ('c2200000-0000-4000-8000-000000000001','reader',true),
 ('c2200000-0000-4000-8000-000000000002','reader',true),
 ('c2200000-0000-4000-8000-000000000003','reader',true),
 ('c2200000-0000-4000-8000-000000000004','reader',true);
insert into public.reader_credit_ledger(id,user_id,amount,source) values
 ('c2210000-0000-4000-8000-000000000001','c2200000-0000-4000-8000-000000000001',5,'purchase'),
 ('c2210000-0000-4000-8000-000000000002','c2200000-0000-4000-8000-000000000001',7,'promo'),
 ('c2210000-0000-4000-8000-000000000003','c2200000-0000-4000-8000-000000000001',-4,'contribution'),
 ('c2210000-0000-4000-8000-000000000004','c2200000-0000-4000-8000-000000000002',4,'promo');
