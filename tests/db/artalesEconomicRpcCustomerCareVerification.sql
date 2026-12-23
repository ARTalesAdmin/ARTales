-- Synthetic disposable-only; run after exact C4a and customer-care migrations.
do $$
begin
 if has_table_privilege('anon','public.artales_customer_cases','SELECT,INSERT,UPDATE,DELETE')
  or has_table_privilege('authenticated','public.artales_customer_cases','SELECT,INSERT,UPDATE,DELETE')
  or has_table_privilege('authenticated','public.artales_customer_case_events','SELECT,INSERT,UPDATE,DELETE')
  or has_table_privilege('service_role','public.artales_customer_case_events','UPDATE,DELETE')
  or has_function_privilege('authenticated','public.artales_create_customer_case(uuid,uuid,uuid,uuid,text,text)','EXECUTE')
  or has_function_privilege('anon','public.artales_append_customer_case_event(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,integer,text,date,boolean,text)','EXECUTE')
  then raise exception 'Unexpected customer care access'; end if;
end; $$;
set role service_role;
do $$
declare
 admin uuid:='c4100000-0000-4000-8000-000000000003';
 reader uuid:='c4100000-0000-4000-8000-000000000001';
 editor uuid:='c4100000-0000-4000-8000-000000000002';
 c uuid:='c4200000-0000-4000-8000-000000000001';
 e uuid:='c4200000-0000-4000-8000-000000000002';
 e2 uuid:='c4200000-0000-4000-8000-000000000003';
 e3 uuid:='c4200000-0000-4000-8000-000000000004';
begin
 begin perform public.artales_create_customer_case(editor,c,reader,null,'payment','Synthetic'); raise exception 'expected rejection';
 exception when raise_exception then if sqlerrm<>'admin_required' then raise; end if; end;
 if public.artales_create_customer_case(admin,c,reader,null,'payment','Synthetic')<>c
 or public.artales_create_customer_case(admin,c,reader,null,'payment','Synthetic')<>c
 or public.artales_create_customer_case(admin,e,reader,null,'payment','Synthetic')<>c
 then raise exception 'Case replay changed identity'; end if;
 begin perform public.artales_create_customer_case(admin,c,reader,null,'payment','Different'); raise exception 'expected rejection';
 exception when raise_exception then if sqlerrm<>'request_conflict' then raise; end if; end;
 begin perform public.artales_append_customer_case_event(admin,e,editor,c,0,'inbox','Text',null,'Subject',null,null,null,null,true); raise exception 'expected rejection';
 exception when raise_exception then if sqlerrm<>'case_not_found' then raise; end if; end;
 if public.artales_append_customer_case_event(admin,e,reader,c,0,'inbox','Text',null,'Subject',null,null,null,null,true)<>e
 or public.artales_append_customer_case_event(admin,e,reader,c,0,'inbox','Text',null,'Subject',null,null,null,null,true)<>e
 or public.artales_append_customer_case_event(admin,e2,reader,c,1,'inbox','Text',null,'Subject',null,null,null,null,true)<>e
 then raise exception 'Inbox replay changed identity'; end if;
 if (select count(*) from public.artales_inbox_messages where delivery_key='customer-care:'||e::text)<>1 then raise exception 'Duplicate message'; end if;
 if (select revision from public.artales_customer_cases where id=c)<>1 then raise exception 'Replay advanced revision'; end if;
 begin perform public.artales_append_customer_case_event(admin,e2,reader,c,0,'note','Stale',null,null,null,null,null,null,true); raise exception 'expected rejection';
 exception when raise_exception then if sqlerrm<>'stale_case' then raise; end if; end;
 perform public.artales_append_customer_case_event(admin,e2,reader,c,1,'refund','Manual proof','BANK-REF-TEST',null,null,500,'CZK',current_date,true);
 begin perform public.artales_append_customer_case_event(admin,e3,reader,c,2,'refund','Duplicate','bank-ref-test',null,null,500,'CZK',current_date,true); raise exception 'expected rejection';
 exception when unique_violation then null; end;
 if (select revision from public.artales_customer_cases where id=c)<>2 then raise exception 'Duplicate refund advanced case'; end if;
 perform public.artales_append_customer_case_event(admin,e3,reader,c,2,'status','Manually resolved',null,null,'closed',null,null,null,true);
 if (select status from public.artales_customer_cases where id=c)<>'closed' then raise exception 'Case did not close'; end if;
 if (select count(*) from public.artales_customer_case_events where case_id=c)<>3 then raise exception 'Incorrect event count'; end if;
 perform public.artales_append_customer_case_event(admin,gen_random_uuid(),reader,c,3,'status','Reply',null,null,'open',null,null,null,true);
 begin perform public.artales_append_customer_case_event(admin,gen_random_uuid(),reader,c,4,'email','Sent','Message-1',null,null,null,null,current_date,true);
 raise exception 'Missing sender accepted'; exception when raise_exception then if sqlerrm<>'invalid_sender' then raise; end if; end;
 begin perform public.artales_append_customer_case_event(admin,gen_random_uuid(),reader,c,4,'email','Sent','Message-1',null,null,null,null,current_date,true,'info@artales.net.example');
 raise exception 'Invalid domain accepted'; exception when check_violation then null; end;
 e:=gen_random_uuid();
 perform public.artales_append_customer_case_event(admin,e,reader,c,4,'email','Sent','Message-1',null,null,null,null,current_date,true,'support@artales.net');
 perform public.artales_append_customer_case_event(admin,e,reader,c,4,'email','Sent','Message-1',null,null,null,null,current_date,true,'support@artales.net');
 begin perform public.artales_append_customer_case_event(admin,e,reader,c,4,'email','Sent','Message-1',null,null,null,null,current_date,true,'payments@artales.net');
 raise exception 'Conflicting sender accepted'; exception when raise_exception then if sqlerrm<>'request_conflict' then raise; end if; end;
 if (select sender_alias from public.artales_customer_case_events where id=e) is distinct from 'support@artales.net'
 or (select revision from public.artales_customer_cases where id=c)<>5 then raise exception 'Incorrect email history'; end if;
end; $$;
reset role;
