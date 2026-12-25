-- Disposable synthetic fixture; run after C3a.3 tests.
do $$ declare t text;f regprocedure;r text;
begin
 foreach t in array array['withdrawal_notices','withdrawal_case_links'] loop
  if not (select relrowsecurity from pg_class where oid=('artales_legal_private.'||t)::regclass) then raise exception 'Missing notice RLS';end if;
  foreach r in array array['anon','authenticated'] loop
   if has_table_privilege(r,'artales_legal_private.'||t,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') then raise exception 'Notice browser grant';end if;
  end loop;
  if has_table_privilege('service_role','artales_legal_private.'||t,'UPDATE,DELETE,TRUNCATE') then raise exception 'Evidence mutable';end if;
 end loop;
 foreach f in array array['public.artales_receive_withdrawal(uuid,uuid,text,text,text,text)'::regprocedure,'public.artales_attach_withdrawal(uuid,uuid,uuid,uuid,uuid)'::regprocedure,'public.artales_admin_withdrawals(uuid,uuid,integer)'::regprocedure] loop
  if has_function_privilege('anon',f,'EXECUTE') or has_function_privilege('authenticated',f,'EXECUTE') or not has_function_privilege('service_role',f,'EXECUTE') or (select prosecdef from pg_proc where oid=f) then raise exception 'Bad notice RPC grants';end if;
 end loop;
 if exists(select 1 from artales_legal_private.withdrawal_notices) then raise exception 'Historical notices invented';end if;
end $$;
set role service_role;
do $$ declare u uuid:='c3100000-0000-4000-8000-000000000001'; v uuid:='c3100000-0000-4000-8000-000000000002'; a uuid:='c1000000-0000-4000-8000-000000000001'; o uuid; n uuid:='c3500000-0000-4000-8000-000000000001'; n2 uuid:='c3500000-0000-4000-8000-000000000002'; n3 uuid:='c3500000-0000-4000-8000-000000000003'; n4 uuid:='c3500000-0000-4000-8000-000000000004'; r jsonb; c uuid;
begin
 select q.order_id into strict o from artales_legal_private.qr_confirmations q join artales_legal_private.qr_reviews rev on rev.id=q.review_id where rev.request_key='c3-credit';
 r:=public.artales_receive_withdrawal(n,u,'Test Čtenář',o::text,'reader@example.test','cs');
 if r->>'id' is distinct from n::text or r->>'sha256' is distinct from encode(sha256(convert_to(r->>'acknowledgement','UTF8')),'hex') then raise exception 'Missing exact receipt';end if;
 if public.artales_receive_withdrawal(n,u,'Test Čtenář',o::text,'reader@example.test','cs') is distinct from r then raise exception 'Notice replay changed';end if;
 select case_id into strict c from artales_legal_private.withdrawal_case_links where notice_id=n and order_id=o and user_id=u;
 perform public.artales_receive_withdrawal(n2,u,'Test Čtenář',o::text,'reader@example.test','cs');
 if not exists(select 1 from artales_legal_private.withdrawal_case_links where notice_id=n2 and case_id=c) then raise exception 'Repeated order spawned duplicate case';end if;
 perform public.artales_receive_withdrawal(n3,v,'Other',o::text,'other@example.test','en');
 perform public.artales_receive_withdrawal(n4,null,'Anonymous',o::text,'anon@example.test','en');
 if exists(select 1 from artales_legal_private.withdrawal_case_links where notice_id in (n3,n4)) then raise exception 'Unverified notice linked';end if;
 if public.artales_admin_withdrawals(a,null,1)->>'total' is distinct from '2' then raise exception 'Unlinked notices not visible';end if;
 begin perform public.artales_attach_withdrawal(v,n4,u,o,null);raise exception 'Reader attached';exception when raise_exception then if sqlerrm<>'admin_required' then raise;end if;end;
 begin perform public.artales_attach_withdrawal(a,n4,v,o,null);raise exception 'Cross account attachment';exception when raise_exception then if sqlerrm<>'invalid_customer_order' then raise;end if;end;
 if public.artales_attach_withdrawal(a,n4,u,o,c) is distinct from c then raise exception 'Manual matching failed';end if;
 if public.artales_attach_withdrawal(a,n4,u,o,c) is distinct from c then raise exception 'Attachment replay failed';end if;
 if public.artales_admin_withdrawals(a,c,1)->>'total' is distinct from '3' then raise exception 'Case not holding full notice history';end if;
 begin perform public.artales_receive_withdrawal(n,u,'Changed',o::text,'reader@example.test','cs');raise exception 'Changed retry accepted';exception when raise_exception then if sqlerrm<>'request_conflict' then raise;end if;end;
end $$;
reset role;
do $$ begin
 begin update artales_legal_private.withdrawal_notices set customer_name='altered';raise exception 'Notice mutable';exception when check_violation then null;end;
end $$;
select 'PASS: immutable withdrawals, replay, owner link, anonymous/mismatched notices, manual admin attachment, case reuse and role isolation';
