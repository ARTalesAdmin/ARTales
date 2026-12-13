set role service_role;
do $$
declare
  v_admin uuid:='c1000000-0000-4000-8000-000000000001';
  v_editor uuid:='c2400000-0000-4000-8000-000000000001';
  v_user uuid:='c2400000-0000-4000-8000-000000000002';
  v_future uuid:='c2400000-0000-4000-8000-000000000003';
  v_expired uuid:='c2400000-0000-4000-8000-000000000004';
  v_large uuid:='c2400000-0000-4000-8000-000000000005';
  v_inactive uuid:='c2400000-0000-4000-8000-000000000006';
  v_welcome uuid:='c2400000-0000-4000-8000-000000000007';
  w1 uuid:='22222222-2222-4222-8222-222222222222';
  w2 uuid:='33333333-3333-4333-8333-333333333333';
  r jsonb; s jsonb; v_request_id uuid; v_entitlement_id uuid; v_old_id uuid; v_original jsonb;
  original_application_name text:=current_setting('application_name',true);
begin
  -- A stale old app must not create a grant or request after DB-first cutover.
  begin
    insert into public.reader_entitlements(user_id,work_id,entitlement_type,source)
      values(v_user,w2,'online_read','manual_grant');
    raise exception 'Stale manual grant accepted';
  exception when check_violation then
    if sqlerrm<>'Manual grant requires canonical RPC' then raise; end if;
  end;
  begin
    insert into public.reader_entitlement_requests(requested_by_user_id,target_user_id,work_id)
      values(v_editor,v_user,w2);
    raise exception 'Stale recommendation accepted';
  exception when check_violation then
    if sqlerrm<>'Entitlement request requires canonical RPC' then raise; end if;
  end;
  r:=public.artales_read_wallet_totals(v_large);
  if r->>'at_credit_balance' is distinct from '1101' or r->>'member_unlock_balance' is distinct from '1102'
    or r->>'patronage_total_at' is distinct from '1005' then raise exception 'Incomplete or mixed wallet totals: %',r; end if;
  if public.artales_read_wallet_totals(v_inactive)->>'code' is distinct from 'invalid_account' then
    raise exception 'Inactive account returned totals'; end if;
  r:=public.artales_gift_reader_credit(v_large,3,'c2420000-0000-4000-8000-000000000001');
  s:=public.artales_read_wallet_totals(v_large);
  if r->>'code' is distinct from 'credit_gifted' or s->>'at_credit_balance' is distinct from '1098'
    or s->>'gifted_at' is distinct from '3' or s->>'patronage_total_at' is distinct from '1008' then
    raise exception 'Incorrect complete gift/support aggregates: %',s; end if;
  if public.artales_grant_manual_online_read(v_editor,v_user,w1,null)->>'code' is distinct from 'invalid_actor'
    or public.artales_request_online_read_grant(v_user,v_user,w1,null)->>'code' is distinct from 'invalid_actor'
    or public.artales_request_online_read_grant(v_editor,v_inactive,w1,null)->>'code' is distinct from 'invalid_account' then
    raise exception 'Grant/request actor or account bypass'; end if;
  r:=public.use_at_credit_online_unlock(v_user,w1);
  v_entitlement_id:=(r->>'entitlement_id')::uuid;
  select to_jsonb(e) into v_original from public.reader_entitlements e where id=v_entitlement_id;
  s:=public.artales_grant_manual_online_read(v_admin,v_user,w1,'No rewrite');
  if r->>'code' is distinct from 'credit_unlock_used' or s->>'code' is distinct from 'already_granted'
    or (select to_jsonb(e) from public.reader_entitlements e where id=v_entitlement_id) is distinct from v_original
    then raise exception 'Manual grant rewrote legitimate access: %',s; end if;
  -- One review outcome and exact actor/note replay; original paid grant stays.
  r:=public.artales_request_online_read_grant(v_editor,v_user,w1,'Recommend');
  v_request_id:=(r->>'request_id')::uuid;
  s:=public.artales_request_online_read_grant(v_editor,v_user,w1,'Recommend');
  if s->>'code' is distinct from 'request_exists' or s->>'request_id' is distinct from v_request_id::text then
    raise exception 'Duplicate pending request'; end if;
  if public.artales_review_entitlement_request(v_editor,v_request_id,'approved',null)->>'code' is distinct from 'invalid_actor' then
    raise exception 'Editor reviewed request'; end if;
  r:=public.artales_review_entitlement_request(v_admin,v_request_id,'approved','Approved');
  if r->>'code' is distinct from 'approved' or r->>'grant_outcome' is distinct from 'already_granted'
    or public.artales_review_entitlement_request(v_admin,v_request_id,'approved','Approved') is distinct from r
    or public.artales_review_entitlement_request(v_admin,v_request_id,'rejected','Approved')->>'code' is distinct from 'request_already_reviewed'
    or public.artales_review_entitlement_request(v_admin,v_request_id,'approved','Changed')->>'code' is distinct from 'request_already_reviewed'
    or (select to_jsonb(e) from public.reader_entitlements e where id=v_entitlement_id) is distinct from v_original
    then raise exception 'Review replay/conflict or provenance failed: %',r; end if;
  begin
    update public.reader_entitlement_requests set status='pending' where id=v_request_id;
    raise exception 'Terminal request reopened';
  exception when check_violation then
    if sqlerrm<>'Entitlement review is terminal' then raise; end if;
  end;
  begin
    update public.reader_entitlements set source='manual_grant' where id=v_entitlement_id;
    raise exception 'Active paid access reclassified';
  exception when check_violation then
    if sqlerrm<>'Existing active entitlement must be preserved' then raise; end if;
  end;
  begin
    insert into public.reader_entitlements(user_id,work_id,entitlement_type,source) values(v_user,w2,'online_read','credit_spend');
    raise exception 'Unfunded paid grant accepted';
  exception when check_violation then
    if sqlerrm<>'New paid grant requires funding identity' then raise; end if;
  end;
  -- Future grant conflict must not consume AT or welcome benefit.
  if public.artales_grant_manual_online_read(v_admin,v_future,w1,null)->>'code' is distinct from 'scheduled_grant_conflict'
    or public.use_at_credit_online_unlock(v_future,w1)->>'code' is distinct from 'scheduled_grant_conflict'
    or public.artales_claim_welcome_unlock(v_future,w1)->>'code' is distinct from 'scheduled_grant_conflict'
    or (select sum(amount) from public.reader_credit_ledger where user_id=v_future and credit_type='at_credit')<>5
    or (select welcome_unlock_claimed_at from public.profiles where id=v_future) is not null then
    raise exception 'Scheduled grant overwritten or charged'; end if;
  select id into v_old_id from public.reader_entitlements where user_id=v_expired and work_id=w1;
  r:=public.artales_grant_manual_online_read(v_admin,v_expired,w1,'New independent grant');
  if r->>'code' is distinct from 'granted' or r->>'entitlement_id'=v_old_id::text
    or not exists(select 1 from public.reader_entitlements where id=v_old_id and not is_active and source='promo')
    or not exists(select 1 from public.reader_entitlements where id=(r->>'entitlement_id')::uuid and source='manual_grant' and expires_at is null)
    then raise exception 'Expired grant history not preserved'; end if;
  -- Paid then welcome regrant: stale current funding marker removed while
  -- immutable historical debit survives. Force deferred constraints first.
  r:=public.use_at_credit_online_unlock(v_welcome,w1);
  v_entitlement_id:=(r->>'entitlement_id')::uuid;
  set constraints all immediate;
  set constraints all deferred;
  update public.reader_entitlements set is_active=false where id=v_entitlement_id;
  s:=public.artales_claim_welcome_unlock(v_welcome,w1);
  if s->>'code' is distinct from 'welcome_claimed'
    or exists(select 1 from public.reader_entitlements where id=(s->>'entitlement_id')::uuid and metadata ? 'economic_funding_v1')
    or not exists(select 1 from public.reader_credit_ledger where id=(r->>'debit_id')::uuid and metadata ? 'economic_benefit_v1') then
    raise exception 'Welcome regrant failed or retained stale paid marker: %',s; end if;
  -- Legacy terminal review has no fabricated replay evidence.
  select id into v_request_id from public.reader_entitlement_requests where target_user_id=v_user and economic_review_result is null and status='approved';
  if public.artales_review_entitlement_request(v_admin,v_request_id,'approved',null)->>'code' is distinct from 'request_already_reviewed' then
    raise exception 'Legacy terminal review guessed'; end if;
  set constraints all immediate;
  if current_setting('application_name',true) is distinct from original_application_name then
    raise exception 'Entitlement RPC scope escaped function';
  end if;
  raise notice 'PASS: stale manual writers rejected and scoped marker restored';
  raise notice 'PASS: full wallet totals, actor checks, paid grant preservation, review replay, future/expired grant, welcome regrant and no fabricated legacy evidence';
end;
$$;
reset role;

-- Force a failure on the final review update after new entitlement insertion.
create function public.ci_reject_entitlement_review() returns trigger language plpgsql as $$
begin
  if new.admin_note='CI forced review failure' then raise exception 'CI forced review failure' using errcode='23514'; end if;
  return new;
end;
$$;
create trigger ci_reject_entitlement_review before update on public.reader_entitlement_requests
for each row execute function public.ci_reject_entitlement_review();
set role service_role;
do $$
declare a uuid:='c1000000-0000-4000-8000-000000000001';
  e uuid:='c2400000-0000-4000-8000-000000000001'; u uuid:='c2400000-0000-4000-8000-000000000002';
  w uuid:='33333333-3333-4333-8333-333333333333'; q uuid; r jsonb;
begin
  r:=public.artales_request_online_read_grant(e,u,w,'Rollback fixture');
  q:=(r->>'request_id')::uuid;
  begin
    perform public.artales_review_entitlement_request(a,q,'approved','CI forced review failure');
    raise exception 'Review failure did not propagate';
  exception when check_violation then
    if sqlerrm<>'CI forced review failure' then raise; end if;
  end;
  if not exists(select 1 from public.reader_entitlement_requests where id=q and status='pending' and economic_review_result is null)
    or exists(select 1 from public.reader_entitlements where user_id=u and work_id=w) then
    raise exception 'Partial approval survived rollback';
  end if;
  r:=public.artales_review_entitlement_request(a,q,'approved','Retry');
  if r->>'code' is distinct from 'approved' or r->>'grant_outcome' is distinct from 'granted' then
    raise exception 'Review retry failed: %',r; end if;
  raise notice 'PASS: atomic request approval, rollback and safe retry';
end;
$$;
reset role;
drop trigger ci_reject_entitlement_review on public.reader_entitlement_requests;
drop function public.ci_reject_entitlement_review();
