-- Disposable only; real stored documents, synthetic mail bodies and contact.
do $$
begin
 if has_table_privilege('authenticated','artales_legal_private.qr_communication_email_envelopes','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('anon','artales_legal_private.qr_communication_email_envelopes','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
 or has_table_privilege('service_role','artales_legal_private.qr_communication_email_envelopes','UPDATE,DELETE,TRUNCATE')
 or has_column_privilege('service_role','artales_legal_private.qr_communication_email_envelopes','pinned_at','INSERT')
 or has_function_privilege('authenticated','public.artales_read_pinned_qr_document_email(uuid)','execute')
 or has_function_privilege('anon','public.artales_pin_qr_document_email(uuid,uuid,uuid,text,text,text,timestamptz,timestamptz)','execute')
 or has_function_privilege('authenticated','public.artales_pin_qr_document_email(uuid,uuid,uuid,text,text,text,timestamptz,timestamptz)','execute')
 or not has_function_privilege('service_role','public.artales_pin_qr_document_email(uuid,uuid,uuid,text,text,text,timestamptz,timestamptz)','execute')
 or has_function_privilege('service_role','artales_legal_private.guard_qr_email_envelope()','execute')
 or exists(select 1 from artales_legal_private.qr_communication_email_envelopes)
 then raise exception 'Email envelope ACL or backfill mismatch'; end if;
end $$;
begin;
update public.profiles set email='ci-document-recipient@example.invalid'
 where id='c1000000-0000-4000-8000-000000000002';
set local role service_role;
do $$
declare j artales_legal_private.qr_communication_email_jobs%rowtype;
 q artales_legal_private.qr_communication_queue%rowtype; d artales_legal_private.qr_communication_documents%rowtype;
 body jsonb; payload text; digest text; altered text; a jsonb; readback jsonb;
 observed timestamptz; confirmed timestamptz; historical uuid;
begin
 for j in select * from artales_legal_private.qr_communication_email_jobs loop
   select * into strict q from artales_legal_private.qr_communication_queue where id=j.queue_id;
   select * into strict d from artales_legal_private.qr_communication_documents where queue_id=j.queue_id;
   observed:=clock_timestamp(); confirmed:=observed-interval '1 day';
   body:=jsonb_build_object('from','ARTales <notifications@artales.net>','to',jsonb_build_array('ci-document-recipient@example.invalid'),
      'reply_to','info@artales.net','subject',case when q.locale='cs' and q.kind='seller_acceptance' then 'ARTales – potvrzení přijetí objednávky'
         when q.locale='cs' then 'ARTales – potvrzení ověřené platby'
         when q.kind='seller_acceptance' then 'ARTales – order acceptance confirmation' else 'ARTales – verified payment confirmation' end,
      'text','CI only – text','html','<p>CI only</p>','attachments',jsonb_build_array(jsonb_build_object(
        'filename','ARTales-order-'||q.order_id||case q.kind when 'seller_acceptance' then '-seller-acceptance-v1.txt' else '-payment-receipt-v1.txt' end,
        'content',replace(encode(d.content_utf8,'base64'),chr(10),''))));
   payload:='  '||body::text||chr(10); digest:=encode(sha256(convert_to(payload,'UTF8')),'hex');
   if public.artales_read_pinned_qr_document_email(j.queue_id) is not null
   or public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.order_id,j.document_sha256,payload,digest,confirmed,observed)->>'code' is distinct from 'job_mismatch'
   or public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.recipient_user_id,j.document_sha256,payload,repeat('0',64),confirmed,observed)->>'code' is distinct from 'invalid_envelope'
   then raise exception 'Email pin identity/digest mismatch'; end if;
   foreach altered in array array[
      jsonb_set(body,'{to}',jsonb_build_array('other@example.invalid'))::text,
      jsonb_set(body,'{to}',jsonb_build_array('ci-document-recipient@example.invalid','other@example.invalid'))::text,
      jsonb_set(body,'{attachments,0,content}',to_jsonb('YQ=='::text))::text,
      (body||jsonb_build_object('bcc','other@example.invalid'))::text,
      jsonb_set(body,'{from}',to_jsonb('Other <other@example.invalid>'::text))::text,
      'not JSON',
      '{"to":["other@example.invalid"],'||substring(body::text from 2)
   ] loop
     if public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.recipient_user_id,j.document_sha256,
       altered,encode(sha256(convert_to(altered,'UTF8')),'hex'),confirmed,observed)->>'code' is distinct from 'invalid_envelope'
     then raise exception 'Invalid email envelope accepted'; end if;
   end loop;
   a:=public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.recipient_user_id,j.document_sha256,payload,digest,confirmed,observed);
   if a->>'code' is distinct from 'email_envelope_pinned' or a->>'payload_sha256' is distinct from digest
   or public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.recipient_user_id,j.document_sha256,payload,digest,confirmed,clock_timestamp()) is distinct from a
   then raise exception 'Email envelope pin or replay mismatch'; end if;
   altered:=payload||' ';
   if public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.recipient_user_id,j.document_sha256,
       altered,encode(sha256(convert_to(altered,'UTF8')),'hex'),confirmed,observed)->>'code' is distinct from 'envelope_conflict'
   or public.artales_pin_qr_document_email(j.queue_id,q.order_id,q.recipient_user_id,j.document_sha256,payload,digest,confirmed-interval '1 second',observed)->>'code' is distinct from 'envelope_conflict'
   then raise exception 'Email envelope identity rewritten'; end if;
   readback:=public.artales_read_pinned_qr_document_email(j.queue_id);
   if readback->>'payload_json' is distinct from payload or readback->>'payload_sha256' is distinct from digest
     or readback->>'queue_id' is distinct from j.queue_id::text or readback->>'recipient_user_id' is distinct from j.recipient_user_id::text
     or readback->>'document_sha256' is distinct from j.document_sha256 or readback->>'order_id' is distinct from q.order_id::text
     or readback->>'idempotency_key' is distinct from 'qr-document-email/v1/'||j.queue_id
     or readback->>'pinned_at' is distinct from a->>'pinned_at'
     or (readback->>'contact_observed_at')::timestamptz is distinct from observed
     or readback ?| array['sent_at','delivered_at','provider_message_id']
   then raise exception 'Pinned email readback mismatch'; end if;
 end loop;
 if (select count(*) from artales_legal_private.qr_communication_email_envelopes)<>4
 then raise exception 'Email envelope cardinality'; end if;
 select d0.queue_id into strict historical from artales_legal_private.qr_communication_documents d0
 where not exists(select 1 from artales_legal_private.qr_communication_email_jobs j0 where j0.queue_id=d0.queue_id)
 order by d0.materialized_at,d0.queue_id limit 1;
 if public.artales_read_pinned_qr_document_email(historical) is not null then raise exception 'Historical envelope fabricated'; end if;
end $$;
reset role;
do $$
begin
 begin
   update artales_legal_private.qr_communication_email_envelopes set contact_observed_at=clock_timestamp();
   raise exception 'Expected immutable envelope';
 exception when check_violation then if sqlerrm<>'Legal evidence is append-only' then raise; end if; end;
 raise notice 'PASS: four exact pinned email envelopes, private ACL, wrong contact/attachment/digest denied, immutable replay and conflict';
end $$;

-- Before attempts, owner and admin see exactly the existing jobs.
set role service_role;
do $$
declare x record; a jsonb; owner_page jsonb; admin_id uuid:='c1000000-0000-4000-8000-000000000001';
begin
 for x in select distinct q.order_id,q.recipient_user_id from artales_legal_private.qr_communication_email_jobs j
 join artales_legal_private.qr_communication_queue q on q.id=j.queue_id loop
 a:=public.artales_list_pending_qr_emails_for_order(admin_id,x.order_id);
 owner_page:=public.artales_list_pending_qr_emails_for_order(x.recipient_user_id,x.order_id);
 if a is distinct from owner_page or jsonb_array_length(a->'items')<>2
 or public.artales_list_pending_qr_emails_for_order('c4100000-0000-4000-8000-000000000001',x.order_id)->>'code' is distinct from 'order_not_found'
 then raise exception 'Pending email scope mismatch'; end if;
 end loop;
end $$;
reset role;
-- Reuse the four pinned fixtures in this same disposable transaction.
set local role service_role;
do $$
declare e record; a jsonb; result jsonb; observed timestamptz; aid uuid; provider uuid;
begin
 for e in select x.*,q.order_id,j.recipient_user_id from artales_legal_private.qr_communication_email_envelopes x
 join artales_legal_private.qr_communication_queue q on q.id=x.queue_id
 join artales_legal_private.qr_communication_email_jobs j on j.queue_id=x.queue_id loop
 observed:=clock_timestamp();
 if public.artales_begin_qr_email_attempt(e.queue_id,e.order_id,e.recipient_user_id,e.payload_sha256,e.email_confirmed_at,observed-interval '2 minutes')->>'code' is distinct from 'contact_review_required'
 or public.artales_begin_qr_email_attempt(e.queue_id,e.order_id,e.recipient_user_id,repeat('0',64),e.email_confirmed_at,observed)->>'code' is distinct from 'envelope_mismatch'
 then raise exception 'Invalid attempt accepted'; end if;
 a:=public.artales_begin_qr_email_attempt(e.queue_id,e.order_id,e.recipient_user_id,e.payload_sha256,e.email_confirmed_at,observed);
 if a->>'code' is distinct from 'email_attempt_started' then raise exception 'Attempt not started'; end if;
 aid:=(a->>'attempt_id')::uuid;
 if public.artales_begin_qr_email_attempt(e.queue_id,e.order_id,e.recipient_user_id,e.payload_sha256,e.email_confirmed_at,clock_timestamp())->>'code' is distinct from 'attempt_exists'
 or public.artales_read_qr_email_attempt(e.queue_id)->>'outcome' is distinct from 'unconfirmed'
 then raise exception 'Attempt replay or initial state mismatch'; end if;
 provider:=gen_random_uuid();
 result:=public.artales_record_qr_email_attempt_result(e.queue_id,aid,e.payload_sha256,'provider_accepted',provider);
 if result->>'code' is distinct from 'email_attempt_result_recorded'
 or public.artales_record_qr_email_attempt_result(e.queue_id,aid,e.payload_sha256,'provider_accepted',provider) is distinct from result
 or public.artales_record_qr_email_attempt_result(e.queue_id,aid,e.payload_sha256,'unknown',null)->>'code' is distinct from 'result_conflict'
 or public.artales_read_qr_email_attempt(e.queue_id)->>'outcome' is distinct from 'provider_accepted'
 then raise exception 'Result replay or conflict mismatch'; end if;
 end loop;
 raise notice 'PASS: one attempt per envelope, durable result, no duplicate authority';
end $$;
reset role;

set local role service_role;
do $$
declare x record; a jsonb; observed timestamptz; body jsonb; eid text;
begin
 for x in select a0.queue_id,a0.started_at,r.provider_message_id,convert_from(e.payload_utf8,'UTF8')::jsonb as payload
 from artales_legal_private.qr_email_attempts a0 join artales_legal_private.qr_email_attempt_results r on r.attempt_id=a0.attempt_id
 join artales_legal_private.qr_communication_email_envelopes e on e.queue_id=a0.queue_id loop
 observed:=clock_timestamp();body:=x.payload;eid:='msg_'||x.queue_id;
 a:=public.artales_record_qr_email_delivery_event(eid,x.provider_message_id,'email.delivered',observed,repeat('a',64),body->>'from',body->'to'->>0,body->>'subject');
 if a->>'code' is distinct from 'delivery_event_recorded'
 or public.artales_record_qr_email_delivery_event(eid,x.provider_message_id,'email.delivered',observed,repeat('a',64),body->>'from',body->'to'->>0,body->>'subject') is distinct from a
 or public.artales_record_qr_email_delivery_event(eid,x.provider_message_id,'email.delivered',observed,repeat('b',64),body->>'from',body->'to'->>0,body->>'subject')->>'code' is distinct from 'event_conflict'
 or public.artales_record_qr_email_delivery_event(eid||'_bad',x.provider_message_id,'email.delivered',observed,repeat('a',64),body->>'from','wrong@example.invalid',body->>'subject')->>'code' is distinct from 'event_mismatch'
 then raise exception 'Delivery evidence replay or identity mismatch'; end if;
 perform public.artales_record_qr_email_delivery_event(eid||'_sent',x.provider_message_id,'email.sent',x.started_at,repeat('c',64),body->>'from',body->'to'->>0,body->>'subject');
 a:=public.artales_read_qr_email_delivery(x.queue_id);
 if a->>'delivery_observed' is distinct from 'true' or a->>'sent_observed' is distinct from 'true'
 or a->>'event_count' is distinct from '2' then raise exception 'Delivery projection lost evidence'; end if;
 end loop;
 raise notice 'PASS: signed-event storage contract, identity, replay and out-of-order projection';
end $$;
reset role;

do $$
begin
 if has_function_privilege('authenticated','public.artales_read_qr_order_communication(uuid,uuid)','execute')
 or has_function_privilege('anon','public.artales_record_qr_email_manual_review(uuid,uuid,uuid,text,text)','execute')
 or has_table_privilege('service_role','artales_legal_private.qr_email_manual_reviews','UPDATE,DELETE,TRUNCATE')
 then raise exception 'Manual review ACL mismatch'; end if;
end $$;
set local role service_role;
do $$
declare q record; a jsonb; before_state jsonb; item jsonb; actor uuid:='c1000000-0000-4000-8000-000000000001';
begin
 for q in select j.queue_id,j.recipient_user_id,s.order_id from artales_legal_private.qr_communication_email_jobs j
 join artales_legal_private.qr_communication_queue s on s.id=j.queue_id loop
 before_state:=public.artales_read_qr_email_delivery(q.queue_id);
 if public.artales_read_qr_order_communication(q.recipient_user_id,q.order_id)->>'code' is distinct from 'forbidden'
 or public.artales_record_qr_email_manual_review(q.recipient_user_id,q.order_id,q.queue_id,'provider_reviewed','CI-ref')->>'code' is distinct from 'forbidden'
 or public.artales_record_qr_email_manual_review(actor,null,q.queue_id,'provider_reviewed','CI-ref')->>'code' is distinct from 'job_mismatch'
 then raise exception 'Manual review authority mismatch'; end if;
 a:=public.artales_record_qr_email_manual_review(actor,q.order_id,q.queue_id,'provider_reviewed','CI-ref');
 if a->>'code' is distinct from 'manual_review_recorded'
 or public.artales_record_qr_email_manual_review(actor,q.order_id,q.queue_id,'provider_reviewed','CI-ref') is distinct from a
 or public.artales_read_qr_email_delivery(q.queue_id) is distinct from before_state
 then raise exception 'Manual review replay or provider history mismatch'; end if;
 select value into strict item from jsonb_array_elements(public.artales_read_qr_order_communication(actor,q.order_id)->'items') where value->>'queue_id'=q.queue_id::text;
 if item->>'review_count' is distinct from '1' or item->'reviews'->0->>'id' is distinct from a->>'review_id'
 then raise exception 'Manual review projection mismatch'; end if;
 end loop;
 raise notice 'PASS: admin-only manual review, exact replay and unchanged provider history';
end $$;
reset role;
set local role service_role;
do $$
declare x record;
begin
 for x in select distinct q.order_id,q.recipient_user_id from artales_legal_private.qr_communication_email_jobs j
 join artales_legal_private.qr_communication_queue q on q.id=j.queue_id loop
 if public.artales_list_pending_qr_emails_for_order(x.recipient_user_id,x.order_id) is distinct from '{"ok":true,"has_more":false,"items":[]}'::jsonb
 then raise exception 'Attempted email rediscovered'; end if;
 end loop;
 if has_function_privilege('authenticated','public.artales_list_pending_qr_emails_for_order(uuid,uuid)','execute')
 or has_function_privilege('anon','public.artales_list_pending_qr_emails_for_order(uuid,uuid)','execute')
 then raise exception 'Email discovery ACL mismatch'; end if;
 raise notice 'PASS: scoped discovery excludes all attempted emails';
end $$;
reset role;
rollback;
