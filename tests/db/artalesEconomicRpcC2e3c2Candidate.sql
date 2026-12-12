-- C2e.3c.2 isolated candidate: conservative expired mixed funding gate.
-- No new monetary policy or production migration. Whole elapsed mixed
-- membership requires explicit owner policy and individual review.
lock table public.profiles in exclusive mode;
create or replace function artales_economic_private.mixed_membership_return_plan(p_user_id uuid,s jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog
as $$
declare x jsonb; a record; total bigint; disputed bigint; result jsonb:='[]'; observed_at timestamptz:=clock_timestamp();
begin
 if s is null or jsonb_typeof(s->'allocations') is distinct from 'array' then return null; end if;
 for x in select value from jsonb_array_elements(s->'allocations') order by value->>'debit_id' loop
   if (x->>'allocated_at')::bigint=(x->>'debit_at')::bigint then continue; end if;
   if x->>'kind' is distinct from 'membership_activation' or x->>'source' is distinct from 'credit_spend'
     or coalesce((x->>'allocated_at')::bigint,0)<=0 or (x->>'allocated_at')::bigint>=(x->>'debit_at')::bigint then return null; end if;
   -- A fully elapsed mixed period is a separate commercial decision.
   -- Do not promise or automatically return its full co-funded amount.
   -- A previously quoted plan becomes stale if the period ends before
   -- settlement. Mixed periods cannot currently be paused by this path.
   if not exists(select 1 from public.reader_entitlements e where e.id::text=x->>'entitlement_id'
     and e.user_id=p_user_id and e.entitlement_type='membership_access' and e.is_active
     and e.expires_at>observed_at and e.metadata->'economic_funding_v1'=jsonb_build_object('ledger','at','debit_id',x->>'debit_id'))
     then return null; end if;
   total:=0;disputed:=0;
   for a in select aa.* from artales_economic_private.at_allocations aa
     where aa.debit_id::text=x->>'debit_id' and aa.user_id=p_user_id order by aa.emission_id
   loop
     if a.emission_id is null or exists(select 1 from artales_economic_private.at_allocation_returns rt where rt.debit_id=a.debit_id and rt.emission_id=a.emission_id) then return null; end if;
     total:=total+a.quantity;
     if a.emission_id::text=s->>'emission_id' then disputed:=disputed+a.quantity;continue; end if;
     if not artales_economic_private.return_source_eligible(p_user_id,a.emission_id) then return null; end if;
     result:=result||jsonb_build_array(jsonb_build_object('debit_id',a.debit_id,'emission_id',a.emission_id,'quantity',a.quantity));
   end loop;
   if total is distinct from (x->>'debit_at')::bigint or disputed is distinct from (x->>'allocated_at')::bigint then return null; end if;
 end loop;
 return result;
end;
$$;
