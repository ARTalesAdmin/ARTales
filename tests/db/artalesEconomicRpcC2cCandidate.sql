-- C2c isolated candidate, not a production migration. Requires C2b.
-- All grant and review entry points remain server-only SECURITY INVOKER.
lock table public.profiles in exclusive mode;
lock table public.reader_entitlements,public.reader_entitlement_requests in share row exclusive mode;

alter table public.reader_entitlement_requests add column economic_review_result jsonb;
-- No synthetic review evidence for legacy terminal requests.
create function public.artales_guard_entitlement_request()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
begin
  if tg_op='INSERT' then
    if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
      raise exception 'Entitlement request requires canonical RPC' using errcode='23514';
    end if;
    if new.status<>'pending' or new.economic_review_result is not null
      or new.reviewed_by_user_id is not null or new.reviewed_at is not null or new.admin_note is not null then
      raise exception 'New entitlement request must be pending' using errcode='23514';
    end if;
    return new;
  end if;
  if row(new.id,new.requested_by_user_id,new.target_user_id,new.work_id,new.request_type,new.note,new.created_at)
    is distinct from row(old.id,old.requested_by_user_id,old.target_user_id,old.work_id,old.request_type,old.note,old.created_at) then
    raise exception 'Entitlement request facts are immutable' using errcode='23514';
  end if;
  if old.status<>'pending' then
    -- Allow the existing reviewed-by FK ON DELETE SET NULL, but never reopen
    -- a terminal review or change its result/notes/decision time.
    if row(new.status,new.economic_review_result,new.reviewed_at,new.admin_note)
      is distinct from row(old.status,old.economic_review_result,old.reviewed_at,old.admin_note)
      or (new.reviewed_by_user_id is distinct from old.reviewed_by_user_id and new.reviewed_by_user_id is not null) then
      raise exception 'Entitlement review is terminal' using errcode='23514';
    end if;
    return new;
  end if;
  if new.status='pending' then
    if new.economic_review_result is not null or new.reviewed_by_user_id is not null or new.reviewed_at is not null or new.admin_note is not null then
      raise exception 'Pending request cannot contain review evidence' using errcode='23514';
    end if;
  elsif new.status in ('approved','rejected') then
    if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
      raise exception 'Entitlement review requires canonical RPC' using errcode='23514';
    end if;
    if new.reviewed_by_user_id is null or new.reviewed_at is null
      or not exists(select 1 from public.profiles where id=new.reviewed_by_user_id and is_active and role::text='admin')
      or not coalesce(new.economic_review_result @> jsonb_build_object('ok',true,'code',new.status,'request_id',new.id),false) then
      raise exception 'Entitlement review requires matching decision evidence' using errcode='23514';
    end if;
    if new.status='approved' then
      if new.economic_review_result->>'grant_outcome' not in ('granted','already_granted')
        or new.economic_review_result->>'grant_outcome' is null
        or not exists(select 1 from public.reader_entitlements e where e.id=(new.economic_review_result->>'entitlement_id')::uuid
          and e.user_id=new.target_user_id and e.work_id=new.work_id and e.entitlement_type='online_read'
          and e.is_active and e.starts_at<=new.reviewed_at and (e.expires_at is null or e.expires_at>new.reviewed_at)) then
        raise exception 'Approved review lacks matching direct access' using errcode='23514';
      end if;
    elsif new.economic_review_result ? 'entitlement_id' then
      raise exception 'Rejected review cannot claim a grant' using errcode='23514';
    end if;
  else
    raise exception 'Unsupported entitlement request transition' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_entitlement_request() from public,anon,authenticated,service_role;
create trigger artales_entitlement_request_guard before insert or update on public.reader_entitlement_requests
for each row execute function public.artales_guard_entitlement_request();

-- Protect existing grants from accidental reclassification and require the
-- reciprocal debit evidence for every NEW paid grant. Ordinary deactivation
-- and FK cleanup remain separate from this integrity check. Do not repair
-- historical rows or assume old paid grants have proven provenance.
create function public.artales_guard_current_entitlement()
returns trigger language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  f jsonb:=new.metadata->'economic_funding_v1';
  debit public.reader_credit_ledger%rowtype;
  member_debit public.reader_member_unlock_ledger%rowtype;
  v_new_grant boolean:=true;
begin
  if tg_op='UPDATE' then
    if row(new.id,new.user_id,new.work_id,new.entitlement_type)
       is distinct from row(old.id,old.user_id,old.work_id,old.entitlement_type) then
      raise exception 'Entitlement identity is immutable' using errcode='23514';
    end if;
    v_new_grant:=row(new.source,new.starts_at,new.expires_at,new.metadata->'economic_funding_v1',new.is_active)
      is distinct from row(old.source,old.starts_at,old.expires_at,old.metadata->'economic_funding_v1',old.is_active);
    if old.is_active and (old.expires_at is null or old.expires_at>clock_timestamp()) and new.is_active and v_new_grant then
      raise exception 'Existing active entitlement must be preserved' using errcode='23514';
    end if;
  end if;
  -- Old application used grant-then-review in separate requests. Fence new
  -- manual grants before deploying the new UI so stale writers cannot leave
  -- a partially approved request. Keep existing FK SET NULL cleanup possible.
  if new.is_active and new.source='manual_grant' and new.entitlement_type='online_read' then
    if v_new_grant then
      if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
        raise exception 'Manual grant requires canonical RPC' using errcode='23514';
      end if;
    elsif tg_op='UPDATE' and (new.note is distinct from old.note
      or (new.granted_by_user_id is distinct from old.granted_by_user_id and new.granted_by_user_id is not null)) then
      if not (current_user='service_role' and current_setting('application_name',true)='artales_c2_entitlement_rpc_scope') then
        raise exception 'Manual grant requires canonical RPC' using errcode='23514';
      end if;
    end if;
  end if;
  if not new.is_active or not v_new_grant then return new; end if;
  if new.source not in ('credit_spend','subscription_monthly') then
    if f is not null then raise exception 'Nonpaid grant cannot retain paid funding marker' using errcode='23514'; end if;
    return new;
  end if;
  if f is null or jsonb_typeof(f) is distinct from 'object' then
    raise exception 'New paid grant requires funding identity' using errcode='23514';
  end if;
  if f->>'ledger'='at' then
    select * into debit from public.reader_credit_ledger where id=(f->>'debit_id')::uuid;
    if not found or debit.user_id<>new.user_id or debit.credit_type<>'at_credit' or debit.source<>'credit_spend'
       or debit.amount>=0 or debit.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from new.id::text
       or (new.entitlement_type='membership_access' and
           (new.source<>'subscription_monthly' or debit.metadata->>'kind' is distinct from 'membership_activation'))
       or (new.entitlement_type='online_read' and
           (new.source<>'credit_spend' or debit.metadata->>'kind' is distinct from 'online_unlock_spend'
            or debit.metadata->>'work_id' is distinct from new.work_id::text))
       or new.entitlement_type not in ('membership_access','online_read') then
      raise exception 'New paid grant lacks matching AT debit' using errcode='23514';
    end if;
    if new.entitlement_type='membership_access' then
      if new.starts_at is distinct from (debit.metadata->>'starts_at')::timestamptz
        or new.expires_at is distinct from (debit.metadata->>'expires_at')::timestamptz
        or new.metadata->>'plan' is distinct from debit.metadata->>'plan' then
        raise exception 'New membership funding terms mismatch' using errcode='23514';
      end if;
    elsif new.starts_at is distinct from (debit.metadata->'economic_benefit_v1'->>'granted_at')::timestamptz
       or new.expires_at is not null then
      raise exception 'New AT unlock funding terms mismatch' using errcode='23514';
    end if;
  elsif f->>'ledger'='member' then
    select * into member_debit from public.reader_member_unlock_ledger where id=(f->>'debit_id')::uuid;
    if not found or member_debit.user_id<>new.user_id or member_debit.amount<>-1
      or member_debit.source<>'online_unlock_spend' or new.source<>'subscription_monthly'
      or new.entitlement_type<>'online_read'
      or member_debit.metadata->'economic_benefit_v1'->>'entitlement_id' is distinct from new.id::text
      or member_debit.metadata->>'work_id' is distinct from new.work_id::text
      or new.starts_at is distinct from (member_debit.metadata->'economic_benefit_v1'->>'granted_at')::timestamptz
      or new.expires_at is not null then
      raise exception 'New paid grant lacks matching member debit' using errcode='23514';
    end if;
  else
    raise exception 'Unsupported grant funding ledger' using errcode='23514';
  end if;
  -- Reactivation against a historical paid debit is not an authorized refund
  -- or grant operation. C2b allocates a fresh debit for every new paid grant.
  if tg_op='UPDATE' and not old.is_active and f is not distinct from old.metadata->'economic_funding_v1' then
    raise exception 'Historical paid grant cannot be reactivated by replaying funding' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.artales_guard_current_entitlement() from public,anon,authenticated,service_role;
create trigger artales_current_entitlement_guard before insert or update on public.reader_entitlements
for each row execute function public.artales_guard_current_entitlement();

-- The existing per-profile serialization boundary. Preserve an existing
-- currently usable direct grant verbatim (a no-op is not a new independent
-- grant). A future scheduled grant is a conflict, not a reason to take payment.
-- An expired direct grant stays as history; a fresh permanent manual grant
-- gets a fresh ID. Manual grants can still target any existing work, as before.
create function public.artales_grant_manual_online_read(p_actor_id uuid,p_user_id uuid,p_work_id uuid,p_note text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c2_entitlement_rpc_scope'
as $$
declare
  e public.reader_entitlements%rowtype;
  v_now timestamptz;
  v_id uuid;
begin
  if p_actor_id is null or p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok',false,'code','invalid_grant_target');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Entitlement grant requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id in (p_actor_id,p_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if not exists(select 1 from public.profiles where id=p_user_id and is_active) then
    return jsonb_build_object('ok',false,'code','invalid_account');
  end if;
  perform 1 from public.works where id=p_work_id for share;
  if not found then return jsonb_build_object('ok',false,'code','invalid_grant_target'); end if;
  v_now:=clock_timestamp();
  select * into e from public.reader_entitlements where user_id=p_user_id and work_id=p_work_id
    and entitlement_type='online_read' and is_active for update;
  if found then
    if e.expires_at is null or e.expires_at>v_now then
      if e.starts_at>v_now then return jsonb_build_object('ok',false,'code','scheduled_grant_conflict'); end if;
      return jsonb_build_object('ok',true,'code','already_granted','entitlement_id',e.id);
    end if;
    update public.reader_entitlements set is_active=false,updated_at=v_now where id=e.id;
  end if;
  insert into public.reader_entitlements(user_id,work_id,entitlement_type,source,granted_by_user_id,note,starts_at)
    values(p_user_id,p_work_id,'online_read','manual_grant',p_actor_id,p_note,v_now)
    returning id into v_id;
  return jsonb_build_object('ok',true,'code','granted','entitlement_id',v_id);
end;
$$;

create function public.artales_request_online_read_grant(p_actor_id uuid,p_user_id uuid,p_work_id uuid,p_note text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c2_entitlement_rpc_scope'
as $$
declare v_id uuid;
begin
  if p_actor_id is null or p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok',false,'code','invalid_grant_target');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Entitlement request requires READ COMMITTED' using errcode='25000';
  end if;
  perform 1 from public.profiles where id in (p_actor_id,p_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text in ('admin','editor')) then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  if not exists(select 1 from public.profiles where id=p_user_id and is_active) then
    return jsonb_build_object('ok',false,'code','invalid_account');
  end if;
  perform 1 from public.works where id=p_work_id for share;
  if not found then return jsonb_build_object('ok',false,'code','invalid_grant_target'); end if;
  select id into v_id from public.reader_entitlement_requests where requested_by_user_id=p_actor_id
    and target_user_id=p_user_id and work_id=p_work_id and status='pending'
    and request_type='online_read_manual_grant' and note is not distinct from p_note
    order by created_at,id limit 1;
  if found then return jsonb_build_object('ok',true,'code','request_exists','request_id',v_id); end if;
  insert into public.reader_entitlement_requests(requested_by_user_id,target_user_id,work_id,request_type,status,note)
    values(p_actor_id,p_user_id,p_work_id,'online_read_manual_grant','pending',p_note) returning id into v_id;
  return jsonb_build_object('ok',true,'code','request_created','request_id',v_id);
end;
$$;

create function public.artales_review_entitlement_request(p_actor_id uuid,p_request_id uuid,p_decision text,p_admin_note text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
set application_name = 'artales_c2_entitlement_rpc_scope'
as $$
declare
  v_user_id uuid;
  v_work_id uuid;
  q public.reader_entitlement_requests%rowtype;
  g jsonb;
  v_result jsonb;
  v_now timestamptz;
begin
  if p_actor_id is null or p_request_id is null or p_decision is null or p_decision not in ('approved','rejected') then
    return jsonb_build_object('ok',false,'code','invalid_review');
  end if;
  if current_setting('transaction_isolation')<>'read committed' then
    raise exception 'Entitlement review requires READ COMMITTED' using errcode='25000';
  end if;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select target_user_id,work_id into v_user_id,v_work_id from public.reader_entitlement_requests where id=p_request_id;
  if not found then return jsonb_build_object('ok',false,'code','request_not_found'); end if;
  perform 1 from public.profiles where id in (p_actor_id,v_user_id) order by id for update;
  if not exists(select 1 from public.profiles where id=p_actor_id and is_active and role::text='admin') then
    return jsonb_build_object('ok',false,'code','invalid_actor');
  end if;
  select * into q from public.reader_entitlement_requests where id=p_request_id for update;
  if not found or q.target_user_id is distinct from v_user_id or q.work_id is distinct from v_work_id
      or q.request_type<>'online_read_manual_grant' then
    return jsonb_build_object('ok',false,'code','request_changed');
  end if;
  if q.status<>'pending' then
    if q.status=p_decision and q.reviewed_by_user_id=p_actor_id and q.admin_note is not distinct from p_admin_note
      and q.economic_review_result is not null then
      return q.economic_review_result;
    end if;
    return jsonb_build_object('ok',false,'code','request_already_reviewed','status',q.status);
  end if;
  v_result:=jsonb_build_object('ok',true,'code',p_decision,'request_id',q.id);
  if p_decision='approved' then
    g:=public.artales_grant_manual_online_read(p_actor_id,v_user_id,v_work_id,coalesce(p_admin_note,'Approved editor recommendation.'));
    if g->>'ok' is distinct from 'true' then return g; end if;
    v_result:=v_result||jsonb_build_object('grant_outcome',g->>'code','entitlement_id',g->>'entitlement_id');
  end if;
  v_now:=clock_timestamp();
  update public.reader_entitlement_requests set status=p_decision,reviewed_by_user_id=p_actor_id,
    reviewed_at=v_now,admin_note=p_admin_note,updated_at=v_now,economic_review_result=v_result where id=q.id;
  return v_result;
end;
$$;

-- Single consistent snapshot, full SQL aggregates rather than PostgREST row
-- pages. The support figure is the existing display metric, not cash/AT
-- issuance or legal accounts. Preserve the existing valid EUR base/fallback.
create function public.artales_read_wallet_totals(p_user_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog
as $$
  with account as (
    select id from public.profiles where id=p_user_id and is_active
  ), at_totals as (
    select coalesce(sum(l.amount::numeric),0) as balance,
      coalesce(sum(-(l.amount::numeric)) filter(where l.source='contribution' and l.amount<0),0) as gifted
    from public.reader_credit_ledger l where l.user_id=p_user_id and l.credit_type='at_credit'
  ), member_totals as (
    select coalesce(sum(l.amount::numeric),0) as balance
    from public.reader_member_unlock_ledger l where l.user_id=p_user_id
  ), support as (
    select coalesce(sum(case
      when (o.metadata->>'base_amount_eur_cents') ~ '^[0-9]{1,18}$'
        then case when (o.metadata->>'base_amount_eur_cents')::numeric>0
          then (o.metadata->>'base_amount_eur_cents')::numeric
          when upper(o.currency)='EUR' and o.total_amount_cents>0 then o.total_amount_cents::numeric else 0 end
      when upper(o.currency)='EUR' and o.total_amount_cents>0 then o.total_amount_cents::numeric
      else 0 end),0) as minor
    from public.orders o where o.user_id=p_user_id and o.provider='manual_qr'
      and o.status='fulfilled' and o.metadata->>'checkout_kind'='support'
  )
  select coalesce((select jsonb_build_object('ok',true,
    'at_credit_balance',a.balance::text,'member_unlock_balance',m.balance::text,
    'gifted_at',a.gifted::text,'patronage_total_at',floor(a.gifted+s.minor/100)::text,
    'membership',(select jsonb_build_object('starts_at',e.starts_at,'expires_at',e.expires_at,'metadata',e.metadata)
       from public.reader_entitlements e where e.user_id=p_user_id and e.entitlement_type='membership_access'
       and e.is_active and e.starts_at<=statement_timestamp() and (e.expires_at is null or e.expires_at>statement_timestamp())
       order by e.expires_at desc nulls last,e.id limit 1))
    from account cross join at_totals a cross join member_totals m cross join support s),
    jsonb_build_object('ok',false,'code','invalid_account'))
$$;

create or replace function public.use_at_credit_online_unlock(
  p_user_id uuid,
  p_work_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_entitlement_id uuid;
  v_existing boolean;
  v_debit_id uuid := gen_random_uuid();
begin
  if p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true and role::text = 'reader'
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  perform 1 from public.works
  where id = p_work_id and status::text = 'published'
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- Recheck all-library access under the same lock, before taking payment.
  if exists (
    select 1 from public.reader_entitlements
    where user_id = p_user_id and entitlement_type = 'membership_access'
      and is_active = true and starts_at <= v_now
      and (expires_at is null or expires_at > v_now)
      and metadata->>'plan' = 'library'
  ) then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
    and is_active = true
    and starts_at <= v_now
    and (expires_at is null or expires_at > v_now)
  order by created_at desc
  limit 1;

  if v_entitlement_id is not null then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  -- A scheduled legitimate direct grant is not replaced or charged again.
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
  end if;

  select coalesce(sum(amount), 0)
    into v_balance
  from public.reader_credit_ledger
  where user_id = p_user_id and credit_type = 'at_credit';

  if v_balance < 1 then
    return jsonb_build_object('ok', false, 'code', 'not_enough_credit', 'balance', v_balance);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
  order by is_active desc,created_at desc,id
  limit 1;
  v_existing := v_entitlement_id is not null;
  if not v_existing then v_entitlement_id := gen_random_uuid(); end if;

  insert into public.reader_credit_ledger (
    id,
    user_id,
    amount,
    source,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -1,
    'credit_spend',
    'Online reading unlock.',
    jsonb_build_object(
      'kind', 'online_unlock_spend',
      'work_id', p_work_id,
      'economic_benefit_v1',jsonb_build_object('entitlement_id',v_entitlement_id,'granted_at',v_now)
    )
  );

  if v_existing then
    update public.reader_entitlements
      set source = 'credit_spend',
          granted_by_user_id = null,
          note = 'Permanent online reading unlocked with 1 AT Credit.',
          is_active = true,
          starts_at = v_now,
          expires_at = null,
          metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object(
            'kind', 'online_unlock_spend',
            'price_at', 1,
            'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',v_debit_id)
          ),
          updated_at = v_now
    where id = v_entitlement_id;
  else
    insert into public.reader_entitlements (
      id,
      user_id,
      work_id,
      entitlement_type,
      source,
      granted_by_user_id,
      is_active,
      starts_at,
      expires_at,
      note,
      metadata
    ) values (
      v_entitlement_id,
      p_user_id,
      p_work_id,
      'online_read',
      'credit_spend',
      null,
      true,
      v_now,
      null,
      'Permanent online reading unlocked with 1 AT Credit.',
      jsonb_build_object(
        'kind', 'online_unlock_spend',
        'price_at', 1,
        'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','at','debit_id',v_debit_id)
      )
    )
    returning id into v_entitlement_id;
  end if;

  return jsonb_build_object(
    'ok', true,
    'code', 'credit_unlock_used',
    'work_id', p_work_id,
    'entitlement_id', v_entitlement_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - 1
  );
end;
$$;

create or replace function public.use_member_online_unlock(
  p_user_id uuid,
  p_work_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $$
declare
  v_balance bigint;
  v_now timestamptz;
  v_entitlement_id uuid;
  v_existing boolean;
  v_debit_id uuid := gen_random_uuid();
begin
  if p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- All customer debits serialize on the same profile row. At READ COMMITTED,
  -- subsequent balance and entitlement reads observe the previous committed spend.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode = '25000';
  end if;
  perform 1 from public.profiles
  where id = p_user_id and is_active = true and role::text = 'reader'
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_account');
  end if;
  v_now := clock_timestamp();

  perform 1 from public.works
  where id = p_work_id and status::text = 'published'
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid_unlock_target');
  end if;

  -- Recheck all-library access under the same lock, before taking payment.
  if exists (
    select 1 from public.reader_entitlements
    where user_id = p_user_id and entitlement_type = 'membership_access'
      and is_active = true and starts_at <= v_now
      and (expires_at is null or expires_at > v_now)
      and metadata->>'plan' = 'library'
  ) then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
    and is_active = true
    and starts_at <= v_now
    and (expires_at is null or expires_at > v_now)
  order by created_at desc
  limit 1;

  if v_entitlement_id is not null then
    return jsonb_build_object('ok', true, 'code', 'already_unlocked', 'work_id', p_work_id);
  end if;

  -- A scheduled legitimate direct grant is not replaced or charged again.
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
  end if;

  select coalesce(sum(amount), 0)
    into v_balance
  from public.reader_member_unlock_ledger
  where user_id = p_user_id;

  if v_balance < 1 then
    return jsonb_build_object('ok', false, 'code', 'not_enough_member_unlocks', 'balance', v_balance);
  end if;

  select id
    into v_entitlement_id
  from public.reader_entitlements
  where user_id = p_user_id
    and work_id = p_work_id
    and entitlement_type = 'online_read'
  order by is_active desc,created_at desc,id
  limit 1;
  v_existing := v_entitlement_id is not null;
  if not v_existing then v_entitlement_id := gen_random_uuid(); end if;

  insert into public.reader_member_unlock_ledger (
    id,
    user_id,
    amount,
    source,
    related_work_id,
    note,
    metadata
  ) values (
    v_debit_id,
    p_user_id,
    -1,
    'online_unlock_spend',
    p_work_id,
    'Member online unlock used.',
    jsonb_build_object(
      'kind', 'member_online_unlock_spend',
      'work_id', p_work_id,
      'economic_benefit_v1',jsonb_build_object('entitlement_id',v_entitlement_id,'granted_at',v_now)
    )
  );

  if v_existing then
    update public.reader_entitlements
      set source = 'subscription_monthly',
          granted_by_user_id = null,
          note = 'Permanent online reading unlocked with a member unlock.',
          is_active = true,
          starts_at = v_now,
          expires_at = null,
          metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object(
            'kind', 'member_online_unlock_spend',
            'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','member','debit_id',v_debit_id)
          ),
          updated_at = v_now
    where id = v_entitlement_id;
  else
    insert into public.reader_entitlements (
      id,
      user_id,
      work_id,
      entitlement_type,
      source,
      granted_by_user_id,
      is_active,
      starts_at,
      expires_at,
      note,
      metadata
    ) values (
      v_entitlement_id,
      p_user_id,
      p_work_id,
      'online_read',
      'subscription_monthly',
      null,
      true,
      v_now,
      null,
      'Permanent online reading unlocked with a member unlock.',
      jsonb_build_object(
        'kind', 'member_online_unlock_spend',
        'unlocked_at', v_now,
            'economic_funding_v1',jsonb_build_object('ledger','member','debit_id',v_debit_id)
      )
    )
    returning id into v_entitlement_id;
  end if;

  return jsonb_build_object(
    'ok', true,
    'code', 'member_unlock_used',
    'work_id', p_work_id,
    'entitlement_id', v_entitlement_id,
    'debit_id', v_debit_id,
    'balance_before', v_balance,
    'balance_after', v_balance - 1
  );
end;
$$;

create or replace function public.artales_claim_welcome_unlock(p_user_id uuid,p_work_id uuid)
returns jsonb language plpgsql security invoker set search_path=pg_catalog
as $$
declare
  v_claimed timestamptz;
  v_now timestamptz;
  v_entitlement_id uuid;
begin
  if p_user_id is null or p_work_id is null then
    return jsonb_build_object('ok',false,'code','invalid_unlock_target');
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Economic RPC requires READ COMMITTED' using errcode='25000';
  end if;
  select welcome_unlock_claimed_at into v_claimed from public.profiles
    where id=p_user_id and is_active and role::text='reader' for update;
  if not found then return jsonb_build_object('ok',false,'code','invalid_account'); end if;
  v_now := clock_timestamp();
  perform 1 from public.works where id=p_work_id and status::text='published' for share;
  if not found then return jsonb_build_object('ok',false,'code','invalid_unlock_target'); end if;
  select id into v_entitlement_id from public.reader_entitlements
    where user_id=p_user_id and work_id=p_work_id and entitlement_type='online_read'
      and is_active and starts_at<=v_now and (expires_at is null or expires_at>v_now)
    limit 1;
  if found then
    return jsonb_build_object('ok',true,'code','already_unlocked','entitlement_id',v_entitlement_id);
  end if;
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and entitlement_type='membership_access' and is_active and starts_at<=v_now
    and (expires_at is null or expires_at>v_now) and metadata->>'plan'='library') then
    return jsonb_build_object('ok',true,'code','already_unlocked');
  end if;
  if exists(select 1 from public.reader_entitlements where user_id=p_user_id
    and work_id=p_work_id and entitlement_type='online_read' and is_active
    and starts_at>v_now and (expires_at is null or expires_at>v_now)) then
    return jsonb_build_object('ok',false,'code','scheduled_grant_conflict');
  end if;
  if v_claimed is not null then
    return jsonb_build_object('ok',false,'code','welcome_already_used');
  end if;
  select id into v_entitlement_id from public.reader_entitlements
    where user_id=p_user_id and work_id=p_work_id and entitlement_type='online_read'
    order by is_active desc,created_at desc limit 1;
  if found then
    update public.reader_entitlements
      set source='welcome_unlock',granted_by_user_id=null,note='Free Reader welcome unlock.',
        is_active=true,starts_at=v_now,expires_at=null,updated_at=v_now,
        metadata=metadata-'economic_funding_v1'-'kind'-'unlocked_at'-'price_at'
      where id=v_entitlement_id;
  else
    insert into public.reader_entitlements(user_id,work_id,entitlement_type,source,note,starts_at)
      values(p_user_id,p_work_id,'online_read','welcome_unlock','Free Reader welcome unlock.',v_now)
      returning id into v_entitlement_id;
  end if;
  -- Trigger owns the durable claim marker. It is part of this transaction.
  return jsonb_build_object('ok',true,'code','welcome_claimed','entitlement_id',v_entitlement_id);
end;
$$;

revoke insert,update,delete,truncate on public.reader_entitlements,public.reader_entitlement_requests from public,anon,authenticated;
revoke delete,truncate on public.reader_entitlement_requests from service_role;
revoke truncate on public.reader_entitlements from service_role;
do $$
declare f regprocedure;
begin
  foreach f in array array[
    'public.artales_grant_manual_online_read(uuid,uuid,uuid,text)'::regprocedure,
    'public.artales_request_online_read_grant(uuid,uuid,uuid,text)'::regprocedure,
    'public.artales_review_entitlement_request(uuid,uuid,text,text)'::regprocedure,
    'public.artales_read_wallet_totals(uuid)'::regprocedure
  ] loop
    execute format('revoke execute on function %s from public,anon,authenticated,service_role',f);
    execute format('grant execute on function %s to service_role',f);
    if has_function_privilege('anon',f,'execute') or has_function_privilege('authenticated',f,'execute')
      or not has_function_privilege('service_role',f,'execute') then raise exception 'Unexpected C2c RPC ACL: %',f; end if;
  end loop;
  if has_table_privilege('anon','public.reader_entitlements','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.reader_entitlements','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('anon','public.reader_entitlement_requests','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('authenticated','public.reader_entitlement_requests','INSERT,UPDATE,DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.reader_entitlement_requests','DELETE,TRUNCATE')
    or has_table_privilege('service_role','public.reader_entitlements','TRUNCATE') then
    raise exception 'Unexpected C2c entitlement/request ACL';
  end if;
end;
$$;
