-- Verify exact canonical RPCs under the new evidence boundary.
set role service_role;
do $$
declare
  u uuid:='c2300000-0000-4000-8000-000000000001';
  v uuid:='c2300000-0000-4000-8000-000000000002';
  x uuid:='c2300000-0000-4000-8000-000000000003';
  y uuid:='c2300000-0000-4000-8000-000000000004';
  w1 uuid:='22222222-2222-4222-8222-222222222222';
  w2 uuid:='33333333-3333-4333-8333-333333333333';
  k uuid:='c2320000-0000-4000-8000-000000000001';
  r jsonb; s jsonb; grant_id uuid; allowance_id uuid; v_membership_debit_id uuid; old_claim uuid; new_claim uuid;
begin
  if (select quantity from artales_economic_private.member_legacy_opening where user_id=u) is distinct from 1::bigint
    or artales_economic_private.member_emission_remaining('c2310000-0000-4000-8000-000000000001',u) is not null
    or exists(select 1 from artales_economic_private.member_allocations) then raise exception 'Invented member allowance history'; end if;
  r:=public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,k);
  grant_id:=(r->>'entitlement_id')::uuid; allowance_id:=(r->>'allowance_id')::uuid; v_membership_debit_id:=(r->>'debit_id')::uuid;
  if r->>'code' is distinct from 'activated' or grant_id is null or allowance_id is null or v_membership_debit_id is null
    or public.activate_reader_membership_with_credits(u,'basic',2,2,0,false,k) is distinct from r
    or not exists(select 1 from public.reader_credit_ledger where id=v_membership_debit_id and metadata->'economic_benefit_v1'->>'entitlement_id'=grant_id::text)
    or not exists(select 1 from public.reader_entitlements where id=grant_id and metadata->'economic_funding_v1'->>'debit_id'=v_membership_debit_id::text)
    or not exists(select 1 from public.reader_member_unlock_ledger where id=allowance_id and metadata->'economic_funding_v1'->>'debit_id'=v_membership_debit_id::text)
    or artales_economic_private.member_emission_remaining(allowance_id,u) is distinct from 2::bigint
    then raise exception 'Membership funded benefit mismatch: %',r; end if;
  s:=public.use_member_online_unlock(u,w1);
  if s->>'code' is distinct from 'member_unlock_used'
    or not exists(select 1 from artales_economic_private.member_allocations where debit_id=(s->>'debit_id')::uuid and legacy_user_id=u and quantity=1)
    or artales_economic_private.member_emission_remaining(allowance_id,u) is distinct from 2::bigint
    then raise exception 'Legacy member allowance not consumed first: %',s; end if;
  s:=public.use_member_online_unlock(u,w2);
  if s->>'code' is distinct from 'member_unlock_used'
    or not exists(select 1 from artales_economic_private.member_allocations where debit_id=(s->>'debit_id')::uuid and emission_id=allowance_id and quantity=1)
    or not exists(select 1 from public.reader_entitlements where id=(s->>'entitlement_id')::uuid and metadata->'economic_funding_v1'->>'debit_id'=s->>'debit_id')
    or artales_economic_private.member_emission_remaining(allowance_id,u) is distinct from 1::bigint
    then raise exception 'Membership-to-unlock provenance missing: %',s; end if;
  if public.use_member_online_unlock(u,w2)->>'code' is distinct from 'already_unlocked'
    or artales_economic_private.member_emission_remaining(allowance_id,u) is distinct from 1::bigint
    then raise exception 'Member unlock replay consumed allowance'; end if;
  r:=public.use_at_credit_online_unlock(v,w1);
  old_claim:=(r->>'debit_id')::uuid; grant_id:=(r->>'entitlement_id')::uuid;
  if r->>'code' is distinct from 'credit_unlock_used'
    or not exists(select 1 from public.reader_credit_ledger where id=old_claim and metadata->'economic_benefit_v1'->>'entitlement_id'=grant_id::text)
    then raise exception 'AT benefit reference missing: %',r; end if;
  -- Validate all completed claims before intentionally simulating a later
  -- deactivation and re-grant of an entitlement row in a new operation.
  set constraints artales_at_benefit_integrity,artales_member_benefit_integrity immediate;
  set constraints artales_at_benefit_integrity,artales_member_benefit_integrity deferred;
  update public.reader_entitlements set is_active=false where id=grant_id;
  r:=public.use_at_credit_online_unlock(v,w1);
  new_claim:=(r->>'debit_id')::uuid;
  if r->>'code' is distinct from 'credit_unlock_used' or new_claim=old_claim
    or (r->>'entitlement_id')::uuid is distinct from grant_id
    or not exists(select 1 from public.reader_credit_ledger where id=old_claim and metadata->'economic_benefit_v1'->>'entitlement_id'=grant_id::text)
    or not exists(select 1 from public.reader_entitlements where id=grant_id and metadata->'economic_funding_v1'->>'debit_id'=new_claim::text)
    then raise exception 'Historical grant overwritten or new grant not identified: %',r; end if;
  -- A direct debit without a valid matching benefit must fail at the
  -- deferred constraint, rolling back both the debit and its AT allocations.
  begin
    insert into public.reader_credit_ledger(user_id,amount,source,metadata)
      values(x,-1,'credit_spend',jsonb_build_object('kind','online_unlock_spend','work_id',w1));
    set constraints artales_at_benefit_integrity immediate;
    raise exception 'Unlinked AT debit accepted';
  exception when check_violation then
    if sqlerrm<>'Funded debit requires benefit identity' then raise; end if;
  end;
  if exists(select 1 from artales_economic_private.at_allocations where user_id=x)
    or (select sum(amount) from public.reader_credit_ledger where user_id=x)<>5 then raise exception 'Orphan debit rollback failed'; end if;
  begin
    insert into public.reader_member_unlock_ledger(user_id,amount,source) values(y,-1,'online_unlock_spend');
    raise exception 'Member allowance overdraft accepted';
  exception when check_violation then
    if sqlerrm<>'Insufficient member allowance' then raise; end if;
  end;
  begin
    insert into public.reader_member_unlock_ledger(user_id,amount,source,metadata)
      values(y,5,'membership_activation',jsonb_build_object('kind','membership_unlock_allowance'));
    set constraints artales_member_benefit_integrity immediate;
    raise exception 'Unfunded membership allowance accepted';
  exception when check_violation then
    if sqlerrm<>'Member allowance has no matching funded membership' then raise; end if;
  end;
  if exists(select 1 from public.reader_member_unlock_ledger where user_id=y)
    or exists(select 1 from artales_economic_private.member_emissions where user_id=y) then raise exception 'Orphan allowance rollback failed'; end if;
  begin
    update public.reader_member_unlock_ledger set amount=20 where id=allowance_id;
    raise exception 'Allowance mutation accepted';
  exception when check_violation then
    if sqlerrm<>'Member allowance ledger facts are immutable' then raise; end if;
  end;
  set constraints artales_at_benefit_integrity,artales_member_benefit_integrity immediate;
  raise notice 'PASS: membership and unlock provenance, allowance FIFO, replay, re-grant history, orphan rollback, immutable facts';
end;
$$;
reset role;
do $$
begin
  if exists(select 1 from artales_economic_private.member_allocations a
     join public.reader_member_unlock_ledger d on d.id=a.debit_id
     left join public.reader_member_unlock_ledger e on e.id=a.emission_id
     where d.user_id<>a.user_id or d.amount>=0
       or (a.emission_id is not null and (e.user_id<>a.user_id or e.amount<=0)))
    or exists(select 1 from artales_economic_private.member_allocations a
       join public.reader_member_unlock_ledger d on d.id=a.debit_id
       group by a.debit_id,d.amount having sum(a.quantity)<>-(d.amount::bigint))
    or exists(select 1 from artales_economic_private.member_emissions b
       where artales_economic_private.member_emission_remaining(b.emission_id,b.user_id)<0)
    or exists(select 1 from artales_economic_private.member_legacy_opening l
       where l.quantity<(select coalesce(sum(a.quantity),0) from artales_economic_private.member_allocations a where a.legacy_user_id=l.user_id))
    or exists(
      select p.id from public.profiles p
      where coalesce((select sum(e.amount::numeric) from public.reader_member_unlock_ledger e where e.user_id=p.id),0)
      <> coalesce((select quantity from artales_economic_private.member_legacy_opening l where l.user_id=p.id),0)
       + coalesce((select sum(e.amount::numeric) from artales_economic_private.member_emissions b
          join public.reader_member_unlock_ledger e on e.id=b.emission_id where b.user_id=p.id),0)
       - coalesce((select sum(a.quantity) from artales_economic_private.member_allocations a where a.user_id=p.id),0))
    then raise exception 'Member allowance allocation accounting mismatch'; end if;
  raise notice 'PASS: independent member allowance reconciliation';
end;
$$;
