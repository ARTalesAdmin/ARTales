-- C3b: receive declarations, retain exact evidence, link to existing care workflow.
-- No refund, debit, hold, delivery claim or commercial activation.
DO $artales_withdrawal_atomic$
BEGIN
set local lock_timeout='5s';
if not exists(select 1 from supabase_migrations.schema_migrations where version='20261225180203') then
 raise exception 'C3b requires applied C3a.3';
end if;
create table artales_legal_private.withdrawal_notices (
 id uuid primary key,
 submitted_by uuid, -- historical actor, not a mutable account FK
 customer_name text not null check(length(customer_name) between 1 and 200),
 contract_reference text not null check(length(contract_reference) between 1 and 1200),
 acknowledgement_email text not null check(length(acknowledgement_email) between 3 and 254),
 locale text not null check(locale in ('cs','en')),
 submitted_at timestamptz not null check(isfinite(submitted_at)),
 acknowledgement text not null check(length(acknowledgement) between 1 and 4000),
 acknowledgement_sha256 text not null check(acknowledgement_sha256=encode(sha256(convert_to(acknowledgement,'UTF8')),'hex'))
);
-- Link is separate immutable evidence, never rewrite the submitted declaration.
-- IDs remain historical even if a profile is later deleted by the account lifecycle.
create table artales_legal_private.withdrawal_case_links (
 notice_id uuid primary key references artales_legal_private.withdrawal_notices(id),
 case_id uuid not null,
 user_id uuid not null,
 order_id uuid,
 linked_by uuid not null,
 linked_at timestamptz not null default clock_timestamp(),
 link_method text not null check(link_method in ('owned_order','admin_review'))
);
create index withdrawal_notices_received_idx on artales_legal_private.withdrawal_notices(submitted_at,id);
create index withdrawal_case_links_case_idx on artales_legal_private.withdrawal_case_links(case_id,notice_id);
alter table artales_legal_private.withdrawal_notices enable row level security;
alter table artales_legal_private.withdrawal_case_links enable row level security;
revoke all on artales_legal_private.withdrawal_notices,artales_legal_private.withdrawal_case_links from public,anon,authenticated,service_role;
grant select,insert on artales_legal_private.withdrawal_notices,artales_legal_private.withdrawal_case_links to service_role;
create trigger withdrawal_notice_no_rewrite before update or delete on artales_legal_private.withdrawal_notices for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger withdrawal_notice_no_truncate before truncate on artales_legal_private.withdrawal_notices for each statement execute function artales_legal_private.deny_legal_history_rewrite();
create trigger withdrawal_link_no_rewrite before update or delete on artales_legal_private.withdrawal_case_links for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger withdrawal_link_no_truncate before truncate on artales_legal_private.withdrawal_case_links for each statement execute function artales_legal_private.deny_legal_history_rewrite();

-- Match exactly one owned order or an explicitly reviewed account/order/case.
-- Same advisory lock as existing support mutations. Callers hold the notice lock.
create function artales_legal_private.link_withdrawal_case(p_notice uuid,p_actor uuid,p_user uuid,p_order uuid,p_existing uuid,p_method text)
returns uuid language plpgsql security invoker set search_path=pg_catalog as $fn$
declare c public.artales_customer_cases%rowtype; l artales_legal_private.withdrawal_case_links%rowtype; n artales_legal_private.withdrawal_notices%rowtype;
begin
 select * into strict n from artales_legal_private.withdrawal_notices where id=p_notice;
 if p_method='owned_order' then
  if p_actor is distinct from p_user or n.submitted_by is distinct from p_user or p_order is null or p_existing is not null
    or lower(n.contract_reference) is distinct from p_order::text then raise exception 'invalid_owned_link';end if;
 elsif p_method='admin_review' then
  if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 else raise exception 'invalid_link_method';end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-customer-case:'||p_user::text,0));
 if not exists(select 1 from public.profiles where id=p_user)
  or (p_order is not null and not exists(select 1 from public.orders where id=p_order and user_id=p_user)) then raise exception 'invalid_customer_order';end if;
 select * into l from artales_legal_private.withdrawal_case_links where notice_id=p_notice;
 if found then
  if l.user_id=p_user and l.order_id is not distinct from p_order and (p_existing is null or l.case_id=p_existing) then return l.case_id;end if;
  raise exception 'notice_already_linked';
 end if;
 if p_existing is not null then
  select * into c from public.artales_customer_cases where id=p_existing and user_id=p_user and category='refund' and status<>'closed' and order_id is not distinct from p_order for update;
  if not found then raise exception 'invalid_existing_case';end if;
 elsif p_order is not null then
  select * into c from public.artales_customer_cases where user_id=p_user and order_id=p_order and category='refund' and status<>'closed' for update;
 end if;
 if c.id is null then
  insert into public.artales_customer_cases(id,user_id,order_id,category,description,created_by)
  values(gen_random_uuid(),p_user,p_order,'refund','Oznámení o odstoupení od smlouvy / Withdrawal notice: '||p_notice::text,p_actor) returning * into c;
 else
  update public.artales_customer_cases set revision=revision+1,updated_at=clock_timestamp(),status='open' where id=c.id;
 end if;
 insert into artales_legal_private.withdrawal_case_links(notice_id,case_id,user_id,order_id,linked_by,link_method)
 values(p_notice,c.id,p_user,p_order,p_actor,p_method);
 return c.id;
end;$fn$;

create function public.artales_receive_withdrawal(p_request uuid,p_actor uuid,p_name text,p_contract text,p_email text,p_locale text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog set timezone='UTC' as $fn$
declare n artales_legal_private.withdrawal_notices%rowtype; submitted timestamptz:=clock_timestamp(); body text; cs boolean; oid uuid;
begin
 if p_request is null or p_locale is null or p_locale not in ('cs','en')
   or p_name is null or length(btrim(p_name)) not between 1 and 200
   or p_contract is null or length(btrim(p_contract)) not between 1 and 1200
   or p_email is null or length(btrim(p_email)) not between 3 and 254
   or btrim(p_email) !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$'
   or p_name ~ '[[:cntrl:]]' or p_email ~ '[[:cntrl:]]' then raise exception 'invalid_notice';end if;
 p_name:=btrim(p_name);p_contract:=btrim(p_contract);p_email:=btrim(p_email);
 if p_actor is not null and not exists(select 1 from public.profiles where id=p_actor) then p_actor:=null;end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-withdrawal:'||p_request::text,0));
 select * into n from artales_legal_private.withdrawal_notices where id=p_request;
 if found then
  if n.submitted_by is distinct from p_actor or n.customer_name<>p_name or n.contract_reference<>p_contract or n.acknowledgement_email<>p_email or n.locale<>p_locale then raise exception 'request_conflict';end if;
 else
  cs:=p_locale='cs';
  body:=concat_ws(E'\n',case when cs then 'ARTales | Potvrzení přijetí prohlášení o odstoupení od smlouvy' else 'ARTales | Acknowledgement of receipt of withdrawal notice' end,
   'ID: '||p_request::text,case when cs then 'Přijato (UTC): ' else 'Received (UTC): ' end||submitted::text,
   case when cs then 'Jméno: ' else 'Name: ' end||p_name,case when cs then 'Smlouva: ' else 'Contract: ' end||p_contract,
   case when cs then 'E-mail pro potvrzení: ' else 'Acknowledgement email: ' end||p_email,'',
   case when cs then 'Oznamuji, že odstupuji od uvedené smlouvy.' else 'I hereby give notice that I withdraw from the stated contract.' end,'',
   case when cs then 'Potvrzujeme přijetí tohoto prohlášení. Toto potvrzení samo o sobě nedokládá peněžní refundaci.' else 'We acknowledge receipt of this notice. This acknowledgement does not constitute a monetary refund.' end)||E'\n';
  insert into artales_legal_private.withdrawal_notices(id,submitted_by,customer_name,contract_reference,acknowledgement_email,locale,submitted_at,acknowledgement,acknowledgement_sha256)
  values(p_request,p_actor,p_name,p_contract,p_email,p_locale,submitted,body,encode(sha256(convert_to(body,'UTF8')),'hex')) returning * into n;
  -- Do not infer identity or disclose another order even if anonymous input is an exact UUID.
  if p_actor is not null and p_contract ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
   select id into oid from public.orders where id=p_contract::uuid and user_id=p_actor;
   if found then perform artales_legal_private.link_withdrawal_case(n.id,p_actor,p_actor,oid,null,'owned_order');end if;
  end if;
 end if;
 return jsonb_build_object('id',n.id,'received_at',n.submitted_at,'acknowledgement',n.acknowledgement,'sha256',n.acknowledgement_sha256);
end;$fn$;

create function public.artales_attach_withdrawal(p_actor uuid,p_notice uuid,p_user uuid,p_order uuid,p_case uuid)
returns uuid language plpgsql security invoker set search_path=pg_catalog as $fn$
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 if p_notice is null or p_user is null then raise exception 'invalid_link';end if;
 perform pg_advisory_xact_lock(hashtextextended('artales-withdrawal:'||p_notice::text,0));
 return artales_legal_private.link_withdrawal_case(p_notice,p_actor,p_user,p_order,p_case,'admin_review');
end;$fn$;

create function public.artales_admin_withdrawals(p_actor uuid,p_case uuid,p_page integer default 1)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $fn$
declare total bigint; items jsonb;
begin
 if not exists(select 1 from public.profiles where id=p_actor and role='admin' and is_active) then raise exception 'admin_required';end if;
 if p_page is null or p_page not between 1 and 100000 then raise exception 'invalid_page';end if;
 select count(*) into total from artales_legal_private.withdrawal_notices n left join artales_legal_private.withdrawal_case_links l on l.notice_id=n.id
 where (p_case is null and (l.notice_id is null or not exists(select 1 from public.artales_customer_cases c where c.id=l.case_id and c.user_id=l.user_id))) or (p_case is not null and l.case_id=p_case);
 select coalesce(jsonb_agg(to_jsonb(x) order by x.submitted_at,x.id),'[]'::jsonb) into items from (
  select n.id,n.submitted_at,n.customer_name,n.contract_reference,n.acknowledgement_email,n.locale,n.acknowledgement,n.acknowledgement_sha256,n.submitted_by,l.link_method,l.order_id
  from artales_legal_private.withdrawal_notices n left join artales_legal_private.withdrawal_case_links l on l.notice_id=n.id
  where (p_case is null and (l.notice_id is null or not exists(select 1 from public.artales_customer_cases c where c.id=l.case_id and c.user_id=l.user_id))) or (p_case is not null and l.case_id=p_case)
  order by n.submitted_at,n.id limit 25 offset (p_page-1)*25) x;
 return jsonb_build_object('total',total,'items',items);
end;$fn$;

revoke execute on function artales_legal_private.link_withdrawal_case(uuid,uuid,uuid,uuid,uuid,text),public.artales_receive_withdrawal(uuid,uuid,text,text,text,text),public.artales_attach_withdrawal(uuid,uuid,uuid,uuid,uuid),public.artales_admin_withdrawals(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function artales_legal_private.link_withdrawal_case(uuid,uuid,uuid,uuid,uuid,text),public.artales_receive_withdrawal(uuid,uuid,text,text,text,text),public.artales_attach_withdrawal(uuid,uuid,uuid,uuid,uuid),public.artales_admin_withdrawals(uuid,uuid,integer) to service_role;
END;$artales_withdrawal_atomic$;
