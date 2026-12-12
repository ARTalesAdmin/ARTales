#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
a=c1000000-0000-4000-8000-000000000001
b=c4220000-0000-4000-8000-000000000003
u=c4220000-0000-4000-8000-000000000001
v=c4220000-0000-4000-8000-000000000002
psqlq(){ psql -X -v ON_ERROR_STOP=1 -Atq -c "$1"; }
psqlq "insert into public.profiles(id,role,is_active,profile_completed_at,email,preferred_locale) values('$u','reader',true,now(),'race-u@example.invalid','cs'),('$v','reader',true,now(),'race-v@example.invalid','en'),('$b','admin',true,now(),'race-admin@example.invalid','en');"
task(){
  local user="$1" actor="$2" tag="$3" order caseid
  order="$(psqlq "set role service_role; select public.artales_create_manual_qr_order('$user','c4b2-race-$tag','credit_topup','credit_5','DE','sepa_qr','EUR',500,500,5,'Synthetic')->>'order_id';")"
  [[ "$order" =~ ^[0-9a-f-]{36}$ ]]
  [[ "$(psqlq "set role service_role; select public.artales_fulfill_verified_payment('$order','manual_qr','c4b2-original-$tag',500,'EUR','$actor')->>'code';")" == fulfilled ]]
  caseid="$(psqlq "set role service_role; select public.artales_open_economic_correction('$order','$actor','payment_failure')->>'case_id';")"
  [[ "$caseid" =~ ^[0-9a-f-]{36}$ ]]
  psqlq "select id from public.artales_customer_care_tasks where case_id='$caseid';"
}
t="$(task "$u" "$a" one)"
q="$(task "$v" "$b" two)"
[[ "$t" =~ ^[0-9a-f-]{36}$ && "$q" =~ ^[0-9a-f-]{36}$ ]]
# Same task, same expected revision, different admins and event IDs.
psqlq "set role service_role; select coalesce(r->>'kind',r->>'code') from (select public.artales_record_customer_care_event('$a','$t',gen_random_uuid(),0,'prepared',null,null) r) x;" >"$tmp/a" &
x=$!
psqlq "set role service_role; select coalesce(r->>'kind',r->>'code') from (select public.artales_record_customer_care_event('$b','$t',gen_random_uuid(),0,'prepared',null,null) r) x;" >"$tmp/b" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/a"):$(cat "$tmp/b")" in prepared:stale_task|stale_task:prepared) ;; *) echo 'Inconsistent care revision race'; exit 1;; esac
# Same event identity across independent accounts and actors.
eid=c4220000-0000-4000-8000-000000000004
psqlq "set role service_role; select coalesce(r->>'kind',r->>'code') from (select public.artales_record_customer_care_event('$a','$t','$eid',1,'prepared',null,null) r) x;" >"$tmp/a" &
x=$!
psqlq "set role service_role; select coalesce(r->>'kind',r->>'code') from (select public.artales_record_customer_care_event('$b','$q','$eid',0,'prepared',null,null) r) x;" >"$tmp/b" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/a"):$(cat "$tmp/b")" in prepared:event_conflict|event_conflict:prepared) ;; *) echo 'Inconsistent cross-task event identity race'; exit 1;; esac
[[ "$(psqlq "select count(*) from public.artales_customer_care_events where id='$eid';")" == 1 ]]
# Concurrent exact retry on the same task must return one original identity,
# revision and response, not a second event or a stale-task result.
sameid=c4220000-0000-4000-8000-000000000006
same_revision="$(psqlq "select max(revision) from public.artales_customer_care_events where task_id='$t';")"
psqlq "set role service_role; select public.artales_record_customer_care_event('$a','$t','$sameid',$same_revision,'prepared',null,null);" >"$tmp/a" &
x=$!
psqlq "set role service_role; select public.artales_record_customer_care_event('$a','$t','$sameid',$same_revision,'prepared',null,null);" >"$tmp/b" &
y=$!
wait "$x"; wait "$y"
cmp "$tmp/a" "$tmp/b"
grep -F '"kind": "prepared"' "$tmp/a" >/dev/null
[[ "$(psqlq "select count(*) from public.artales_customer_care_events where id='$sameid' and task_id='$t' and revision=$((same_revision+1));")" == 1 ]]
# Establish receipt and race a date extension vs actual reply. Losing reply
# must be retried on refreshed revision; never allow a deadline to survive it.
revision="$(psqlq "select max(revision) from public.artales_customer_care_events where task_id='$t';")"
[[ "$(psqlq "set role service_role; select public.artales_record_customer_care_event('$a','$t',gen_random_uuid(),$revision,'sent_attested','race-mail-001',clock_timestamp())->>'kind';")" == sent_attested ]]
revision=$((revision+1))
[[ "$(psqlq "set role service_role; select public.artales_record_customer_care_event('$a','$t',gen_random_uuid(),$revision,'delivery_attested','race-receipt-001',clock_timestamp())->>'kind';")" == delivery_attested ]]
revision=$((revision+1))
replyid=c4220000-0000-4000-8000-000000000005
observed="$(psqlq "select clock_timestamp();")"
psqlq "set role service_role; select coalesce(r->>'kind',r->>'code') from (select public.artales_record_customer_care_event('$a','$t',gen_random_uuid(),$revision,'review_extended','race-extension-001',clock_timestamp()+interval '400 hours') r) x;" >"$tmp/a" &
x=$!
psqlq "set role service_role; select coalesce(r->>'kind',r->>'code') from (select public.artales_record_customer_care_event('$b','$t','$replyid',$revision,'reply_received','race-reply-001','$observed') r) x;" >"$tmp/b" &
y=$!
wait "$x"; wait "$y"
case "$(cat "$tmp/a"):$(cat "$tmp/b")" in
  stale_task:reply_received) ;;
  review_extended:stale_task)
    [[ "$(psqlq "set role service_role; select public.artales_record_customer_care_event('$b','$t','$replyid',$((revision+1)),'reply_received','race-reply-001','$observed')->>'kind';")" == reply_received ]] ;;
  *) echo 'Inconsistent extension/reply race'; exit 1;;
esac
[[ "$(psqlq "select (kind='reply_received' and review_due_at is null)::text from public.artales_customer_care_events where task_id='$t' order by revision desc limit 1;")" == true ]]
echo 'PASS: competing revision, cross-task event ID, and extension/reply races'
