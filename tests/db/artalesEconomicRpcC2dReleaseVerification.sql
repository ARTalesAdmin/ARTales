-- C2d regression against the production-shaped C1 writer scopes and ACL.
do $$
begin
  if not coalesce((select 'application_name=artales_c1_qr_rpc_scope'=any(proconfig) from pg_proc where oid='public.artales_open_economic_correction(uuid,uuid,text)'::regprocedure),false)
     or not coalesce((select 'application_name=artales_c1_qr_rpc_scope'=any(proconfig) from pg_proc where oid='public.artales_fulfill_verified_payment(uuid,text,text,integer,text,uuid)'::regprocedure),false) then
    raise exception 'C2d lost C1 stale writer scope';
  end if;
  if exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public'
    and p.proname in ('artales_read_economic_correction','artales_dismiss_economic_correction','artales_settle_economic_correction')
    and (p.prosecdef or has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute') or not has_function_privilege('service_role',p.oid,'execute')))
    or has_table_privilege('anon','public.artales_economic_correction_resolutions','SELECT')
    or has_table_privilege('authenticated','public.artales_economic_correction_resolutions','SELECT')
    or has_table_privilege('authenticated','public.artales_economic_correction_resolutions','INSERT')
    or has_table_privilege('service_role','public.artales_economic_correction_resolutions','UPDATE')
    or has_table_privilege('service_role','artales_economic_private.payment_identity_registry','INSERT')
    or not (select relrowsecurity from pg_class where oid='public.artales_economic_correction_resolutions'::regclass)
    or not (select relrowsecurity from pg_class where oid='artales_economic_private.payment_identity_registry'::regclass) then
    raise exception 'C2d economic evidence ACL invalid';
  end if;
  raise notice 'PASS: C2d preserves C1 scoped writer and private evidence ACL';
end;
$$;
