-- C4c.5b isolated candidate: order-scoped administrator review. Human
-- attestation never rewrites provider evidence or authorizes another send.
create table artales_legal_private.qr_email_manual_reviews (
 id uuid primary key default gen_random_uuid(),
 queue_id uuid not null references artales_legal_private.qr_communication_email_jobs(queue_id) on delete restrict,
 actor_id uuid not null references public.profiles(id) on delete restrict,
 review_kind text not null check(review_kind in ('provider_reviewed','alternate_copy_provided','contact_required')),
 evidence_ref text not null check(evidence_ref ~ '^[A-Za-z0-9][A-Za-z0-9._:/-]{0,119}$'),
 recorded_at timestamptz not null default clock_timestamp() check(isfinite(recorded_at)),
 unique(queue_id,actor_id,review_kind,evidence_ref)
);
alter table artales_legal_private.qr_email_manual_reviews enable row level security;
revoke all on artales_legal_private.qr_email_manual_reviews from public,anon,authenticated,service_role;
grant select on artales_legal_private.qr_email_manual_reviews to service_role;
grant insert(queue_id,actor_id,review_kind,evidence_ref) on artales_legal_private.qr_email_manual_reviews to service_role;
create trigger artales_no_email_manual_review_rewrite before update or delete on artales_legal_private.qr_email_manual_reviews
 for each row execute function artales_legal_private.deny_legal_history_rewrite();
create trigger artales_no_email_manual_review_truncate before truncate on artales_legal_private.qr_email_manual_reviews
 for each statement execute function artales_legal_private.deny_legal_history_rewrite();

create function artales_legal_private.guard_qr_email_manual_review() returns trigger
 language plpgsql security invoker set search_path=pg_catalog as $$
begin
 if not exists(select 1 from public.profiles p where p.id=new.actor_id and p.is_active and p.role::text='admin')
 or not exists(select 1 from artales_legal_private.qr_communication_email_jobs j
 join artales_legal_private.qr_communication_queue q on q.id=j.queue_id
 join public.orders o on o.id=q.order_id and o.user_id=j.recipient_user_id and o.provider='manual_qr'
 where j.queue_id=new.queue_id)
 then raise exception 'QR email review authority mismatch' using errcode='23514',constraint='qr_email_manual_review_guard'; end if;
 return new;
end $$;
revoke execute on function artales_legal_private.guard_qr_email_manual_review() from public,anon,authenticated,service_role;
create trigger artales_guard_qr_email_manual_review before insert on artales_legal_private.qr_email_manual_reviews
 for each row execute function artales_legal_private.guard_qr_email_manual_review();

-- No document text, address, payload or provider errors in the projection.
-- Keep simultaneous adverse and delivery observations visible.
create function public.artales_read_qr_order_communication(p_actor_id uuid,p_order_id uuid)
 returns jsonb language plpgsql stable security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare items jsonb;
begin
 if not exists(select 1 from public.profiles p where p.id=p_actor_id and p.is_active and p.role::text='admin')
 then return jsonb_build_object('ok',false,'code','forbidden'); end if;
 if not exists(select 1 from public.orders o where o.id=p_order_id and o.provider='manual_qr')
 then return jsonb_build_object('ok',false,'code','order_not_found'); end if;
 select coalesce(jsonb_agg(jsonb_build_object(
   'queue_id',q.id,'kind',q.kind,'locale',q.locale,'queued_at',q.queued_at,
   'document_ready',d.queue_id is not null,'job_ready',j.queue_id is not null,
   'pinned_at',e.pinned_at,'attempt_started_at',a.started_at,
   'attempt_outcome',case when a.queue_id is null then null else coalesce(r.outcome,'unconfirmed') end,
   'provider_message_id',r.provider_message_id,
   'delivery',public.artales_read_qr_email_delivery(q.id),
   'review_count',(select count(*) from artales_legal_private.qr_email_manual_reviews v where v.queue_id=q.id),
   'reviews',coalesce((select jsonb_agg(to_jsonb(v) order by v.recorded_at desc,v.id desc)
     from (select id,actor_id,review_kind,evidence_ref,recorded_at
       from artales_legal_private.qr_email_manual_reviews m where m.queue_id=q.id
       order by m.recorded_at desc,m.id desc limit 10) v),'[]'::jsonb)
 ) order by q.queued_at,q.id),'[]'::jsonb) into items
 from artales_legal_private.qr_communication_queue q
 left join artales_legal_private.qr_communication_documents d on d.queue_id=q.id
 left join artales_legal_private.qr_communication_email_jobs j on j.queue_id=q.id
 left join artales_legal_private.qr_communication_email_envelopes e on e.queue_id=q.id
 left join artales_legal_private.qr_email_attempts a on a.queue_id=q.id
 left join artales_legal_private.qr_email_attempt_results r on r.attempt_id=a.attempt_id
 where q.order_id=p_order_id;
 if jsonb_array_length(items)>2 then raise exception 'QR communication cardinality mismatch'; end if;
 return jsonb_build_object('ok',true,'order_id',p_order_id,'items',items);
end $$;

create function public.artales_record_qr_email_manual_review(
 p_actor_id uuid,p_order_id uuid,p_queue_id uuid,p_review_kind text,p_evidence_ref text)
 returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog set timezone='UTC' as $$
declare v artales_legal_private.qr_email_manual_reviews%rowtype;
begin
 if current_setting('transaction_isolation')<>'read committed' then
   raise exception 'Manual review requires READ COMMITTED' using errcode='25000'; end if;
 if not exists(select 1 from public.profiles p where p.id=p_actor_id and p.is_active and p.role::text='admin')
 then return jsonb_build_object('ok',false,'code','forbidden'); end if;
 if p_review_kind is null or p_review_kind not in ('provider_reviewed','alternate_copy_provided','contact_required')
 or p_evidence_ref is null or p_evidence_ref !~ '^[A-Za-z0-9][A-Za-z0-9._:/-]{0,119}$'
 then return jsonb_build_object('ok',false,'code','invalid_review'); end if;
 if not exists(select 1 from artales_legal_private.qr_communication_email_jobs j
 join artales_legal_private.qr_communication_queue q on q.id=j.queue_id
 join public.orders o on o.id=q.order_id and o.user_id=j.recipient_user_id and o.provider='manual_qr'
 where j.queue_id=p_queue_id and q.order_id=p_order_id)
 then return jsonb_build_object('ok',false,'code','job_mismatch'); end if;
 insert into artales_legal_private.qr_email_manual_reviews(queue_id,actor_id,review_kind,evidence_ref)
 values(p_queue_id,p_actor_id,p_review_kind,p_evidence_ref)
 on conflict(queue_id,actor_id,review_kind,evidence_ref) do nothing;
 select * into strict v from artales_legal_private.qr_email_manual_reviews
 where queue_id=p_queue_id and actor_id=p_actor_id and review_kind=p_review_kind and evidence_ref=p_evidence_ref;
 return jsonb_build_object('ok',true,'code','manual_review_recorded','queue_id',v.queue_id,
 'review_id',v.id,'review_kind',v.review_kind,'recorded_at',v.recorded_at);
end $$;
revoke execute on function public.artales_read_qr_order_communication(uuid,uuid),
 public.artales_record_qr_email_manual_review(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.artales_read_qr_order_communication(uuid,uuid),
 public.artales_record_qr_email_manual_review(uuid,uuid,uuid,text,text) to service_role;
