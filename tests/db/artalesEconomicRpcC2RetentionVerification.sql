-- Disposable fixture only: compatibility with the EXISTING production
-- FK cleanup contract. This is not a new account deletion or retention policy.
begin;
insert into public.profiles(id,role,is_active) values('c2500000-0000-4000-8000-000000000001','reader',true);
insert into public.works(id) values('c2500000-0000-4000-8000-000000000002');
set local role service_role;
do $$
declare u uuid:='c2500000-0000-4000-8000-000000000001';
  w uuid:='c2500000-0000-4000-8000-000000000002'; r jsonb;
begin
  insert into public.reader_credit_ledger(user_id,amount,source) values(u,5,'promo');
  r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,'c2500000-0000-4000-8000-000000000003');
  if r->>'code' is distinct from 'activated' then raise exception 'Retention fixture membership failed'; end if;
  r:=public.use_member_online_unlock(u,w);
  if r->>'code' is distinct from 'member_unlock_used' then raise exception 'Retention fixture unlock failed'; end if;
  set constraints all immediate;
end;
$$;
reset role;
delete from public.works where id='c2500000-0000-4000-8000-000000000002';
do $$
declare u uuid:='c2500000-0000-4000-8000-000000000001';
  w uuid:='c2500000-0000-4000-8000-000000000002';
begin
  if not exists(select 1 from public.reader_member_unlock_ledger where user_id=u and amount=-1
    and related_work_id is null and metadata->>'work_id'=w::text)
    or exists(select 1 from public.reader_entitlements where user_id=u and work_id=w)
    or not exists(select 1 from artales_economic_private.member_allocations where user_id=u)
    then raise exception 'Existing work cleanup did not preserve ledger evidence'; end if;
end;
$$;
delete from public.profiles where id='c2500000-0000-4000-8000-000000000001';
do $$
declare u uuid:='c2500000-0000-4000-8000-000000000001';
begin
  if exists(select 1 from public.reader_credit_ledger where user_id=u)
    or exists(select 1 from public.reader_member_unlock_ledger where user_id=u)
    or exists(select 1 from public.reader_entitlements where user_id=u)
    or exists(select 1 from artales_economic_private.at_emissions where user_id=u)
    or exists(select 1 from artales_economic_private.at_allocations where user_id=u)
    or exists(select 1 from artales_economic_private.member_emissions where user_id=u)
    or exists(select 1 from artales_economic_private.member_allocations where user_id=u)
    then raise exception 'Existing profile cascade left orphan evidence'; end if;
  raise notice 'PASS: synthetic production-shaped FK cleanup compatibility; no new deletion API';
end;
$$;
rollback;
