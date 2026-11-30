#!/usr/bin/env bash
# Run only after identity lifecycle fixture on isolated PostgreSQL.
set -euo pipefail
[[ "$PGHOST" == 127.0.0.1 && "$PGDATABASE" == postgres ]] || exit 2
[[ "$#" == 1 && -f "$1" ]] || exit 2
root(){ PGPASSWORD=ci-root-only psql -X -qAt -v ON_ERROR_STOP=1 -U postgres "$@"; }
actor(){ local login="$1" uid="$2" query="$3"; PGPASSWORD=ci-actor-only psql -X -qAt -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -U "$login" -c "SET request.jwt.claim.sub='$uid'; $query"; }
reader(){ actor identity_ci_reader "$1" "$2"; }
eq(){ [[ "$1" == "$2" ]] || { echo "FAIL: $3 expected '$2' got '$1'" >&2; exit 1; }; echo "PASS: $3"; }
deny(){ local label="$1" uid="$2" query="$3" out; if out=$(reader "$uid" "$query" 2>&1); then echo "FAIL expected denial $label" >&2; exit 1; fi; [[ "$out" == *42501* ]] || { echo "FAIL unexpected SQLSTATE: $out" >&2; exit 1; }; echo "PASS denied: $label"; }
A=11111111-1111-4111-8111-111111111111
E=22222222-2222-4222-8222-222222222222
R=33333333-3333-4333-8333-333333333333
M=44444444-4444-4444-8444-444444444444
root -f tests/db/artalesActiveAccountFixture.sql >/dev/null
# Validate the fixture and apply precisely the candidate, not an independently coded approximation.
eq "$(reader "$R" "select count(*) from public.reader_notes")" 1 "own note baseline"
eq "$(reader "$E" "select count(*) from public.works")" 2 "editor catalogue baseline"
# Exercise the old policy before cutover, without leaving a fabricated row.
eq "$(reader "$R" "begin; insert into public.activity_log(actor_user_id,target_type,action) values('$R','fixture','synthetic_baseline') returning action; rollback")" synthetic_baseline "baseline client audit insert"
audit_before="$(root -c "select count(*) from public.activity_log")"
root -1 -f "$1" >/dev/null
eq "$(root -c "select count(*) from public.activity_log")" "$audit_before" "migration preserves existing audit rows"
# Missing profile and cross-account ownership must fail independently of activity.
X=ffffffff-ffff-4fff-8fff-ffffffffffff
eq "$(reader "$X" "select count(*) from public.works")" 1 "missing profile public catalogue"
eq "$(reader "$X" "select count(*) from public.reader_notes")" 0 "missing profile private notes denied"
deny "missing profile write" "$X" "insert into public.reader_notes(user_id,marker) values('$X','forbidden')"
eq "$(reader "$R" "select count(*) from public.reader_notes where user_id='$E'")" 0 "reader cannot read another user's note"
deny "reader cannot insert another user's note" "$R" "insert into public.reader_notes(user_id,marker) values('$E','forbidden')"
deny "reader cannot reassign note owner" "$R" "update public.reader_notes set user_id='$E' where user_id='$R'"
eq "$(reader "$R" "delete from public.reader_notes where user_id='$E' returning id")" "" "reader cannot delete another user's note"
own_tables=(author_follows localization_requests work_feedback reader_notes orders order_items purchase_intents reader_credit_ledger reader_entitlement_requests reader_entitlements reader_library_items reader_member_unlock_ledger artales_editorial_escalations)
eq "$(actor identity_ci_anon "" "select count(*) from public.works")" 1 "anonymous published work"
eq "$(actor identity_ci_anon "" "select count(*) from public.collections")" 1 "anonymous visible collection"
for table in author_follows localization_requests work_feedback reader_notes orders order_items purchase_intents reader_credit_ledger reader_entitlement_requests reader_entitlements reader_library_items reader_member_unlock_ledger; do
  eq "$(actor identity_ci_anon "" "select count(*) from public.$table")" 0 "anonymous cannot see $table" 
done
for uid in "$R" "$M" "$E" "$A"; do
  for table in "${own_tables[@]}"; do
    eq "$(reader "$uid" "select count(*) from public.$table")" 1 "active self-scope $table"
  done
  expected=1; if [[ "$uid" == "$A" || "$uid" == "$E" ]]; then expected=2; fi
  eq "$(reader "$uid" "select count(*) from public.works")" "$expected" "active work visibility"
  eq "$(reader "$uid" "select count(*) from public.collections")" "$expected" "active collection visibility"
  eq "$(reader "$uid" "update public.profiles set display_name='Active synthetic' where id='$uid' returning id")" "$uid" "active self-profile edit"
  for table in author_follows localization_requests work_feedback reader_notes; do
    eq "$(reader "$uid" "insert into public.$table(user_id,marker) values('$uid','positive') returning marker")" positive "active insert $table"
  done
  eq "$(reader "$uid" "update public.reader_notes set marker='updated' where user_id='$uid' and marker='positive' returning marker")" updated "active notes update"
  eq "$(reader "$uid" "delete from public.reader_notes where user_id='$uid' and marker='updated' returning marker")" updated "active notes delete"
  eq "$(reader "$uid" "delete from public.author_follows where user_id='$uid' and marker='positive' returning marker")" positive "active unfollow"
  root -c "delete from public.localization_requests where user_id='$uid' and marker='positive'; delete from public.work_feedback where user_id='$uid' and marker='positive'" >/dev/null
  expected=1; [[ "$uid" != "$A" ]] || expected=4
  eq "$(reader "$uid" "select count(*) from public.artales_editorial_capabilities")" "$expected" "active capability scope"
  expected=1; if [[ "$uid" == "$A" || "$uid" == "$E" ]]; then expected=4; fi
  eq "$(reader "$uid" "select count(*) from public.member_submissions")" "$expected" "active submission visibility"
  if [[ "$uid" == "$E" || "$uid" == "$A" ]]; then
    for table in works collections; do
      eq "$(reader "$uid" "update public.$table set marker='private' where marker='private' returning marker")" private "active staff edit $table"
      eq "$(reader "$uid" "insert into public.$table(marker) values('staff-positive') returning marker")" staff-positive "active staff insert $table"
      root -c "delete from public.$table where marker='staff-positive'" >/dev/null
    done
    eq "$(reader "$uid" "update public.member_submissions set marker='seed' where submitted_by_user_id='$R' returning marker")" seed "active staff review"
  else
    deny "nonstaff work insert" "$uid" "insert into public.works(marker) values('forbidden')"
    deny "nonstaff collection insert" "$uid" "insert into public.collections(marker) values('forbidden')"
    eq "$(reader "$uid" "update public.member_submissions set marker='forbidden' where submitted_by_user_id='$uid' returning marker")" "" "nonstaff review denied"
  fi
  # The same claim/session survives a profile change; authorization must read the live state.
  root -c "update public.profiles set is_active=false where id='$uid'" >/dev/null
  eq "$(reader "$uid" "select is_active::text from public.profiles where id='$uid'")" false "inactive can inspect own profile"
  eq "$(reader "$uid" "update public.profiles set display_name='Forbidden' where id='$uid' returning id")" "" "inactive profile update denied"
  eq "$(reader "$uid" "select count(*) from public.works")" 1 "inactive sees only public work"
  eq "$(reader "$uid" "select count(*) from public.collections")" 1 "inactive sees only visible collection"
  for table in "${own_tables[@]}" artales_editorial_capabilities member_submissions; do
    eq "$(reader "$uid" "select count(*) from public.$table")" 0 "inactive cannot read $table"
  done
  for table in author_follows localization_requests work_feedback reader_notes; do
    deny "inactive insert $table" "$uid" "insert into public.$table(user_id,marker) values('$uid','forbidden')"
  done
  eq "$(reader "$uid" "update public.reader_notes set marker='forbidden' where user_id='$uid' returning marker")" "" "inactive note update denied"
  eq "$(reader "$uid" "delete from public.reader_notes where user_id='$uid' returning marker")" "" "inactive note delete denied"
  eq "$(reader "$uid" "delete from public.author_follows where user_id='$uid' returning marker")" "" "inactive unfollow denied"
  deny "inactive work insert" "$uid" "insert into public.works(marker) values('forbidden')"
  deny "inactive collection insert" "$uid" "insert into public.collections(marker) values('forbidden')"
  eq "$(reader "$uid" "update public.works set marker='forbidden' where marker='private' returning marker")" "" "inactive work update denied"
  eq "$(reader "$uid" "update public.collections set marker='forbidden' where marker='private' returning marker")" "" "inactive collection update denied"
  eq "$(reader "$uid" "update public.member_submissions set marker='forbidden' where submitted_by_user_id='$uid' returning marker")" "" "inactive review denied"
  root -c "update public.profiles set is_active=true where id='$uid'" >/dev/null
  eq "$(reader "$uid" "select count(*) from public.reader_notes")" 1 "reactivation restores access without loss"
done
eq "$(root -c "set role service_role; select count(*) from public.reader_notes")" 4 "trusted service role remains intact"
eq "$(root -c "select count(*) from public.reader_notes where marker='seed'")" 4 "no synthetic note loss"
echo ARTALES_A2_ACTIVE_ACCOUNT_POLICY_ISOLATED_PASS

# Assert actual privileges independently of RLS and test direct DML failures.
service(){ root -v VERBOSITY=verbose -c "SET ROLE service_role; $1"; }
deny_service(){ local label="$1" query="$2" out; if out=$(service "$query" 2>&1); then echo "FAIL expected service denial $label" >&2; exit 1; fi; [[ "$out" == *42501* ]] || { echo "FAIL unexpected SQLSTATE: $out" >&2; exit 1; }; echo "PASS denied: $label"; }
deny_anon(){ local label="$1" query="$2" out; if out=$(actor identity_ci_anon "" "$query" 2>&1); then echo "FAIL expected anon denial $label" >&2; exit 1; fi; [[ "$out" == *42501* ]] || { echo "FAIL unexpected SQLSTATE: $out" >&2; exit 1; }; echo "PASS denied: $label"; }
eq "$(root -c "select count(*) from pg_policies where schemaname='public' and tablename='activity_log' and cmd='INSERT'")" 0 "direct insert policy removed"
for uid in "$R" "$M" "$E" "$A"; do
  deny "audit self-insert" "$uid" "insert into public.activity_log(actor_user_id,target_type,action) values('$uid','fixture','forged')"
  deny "audit null actor insert" "$uid" "insert into public.activity_log(target_type,action) values('fixture','forged')"
  deny "audit update" "$uid" "update public.activity_log set action='forged'"
  deny "audit delete" "$uid" "delete from public.activity_log"
  deny "audit truncate" "$uid" "truncate public.activity_log"
done
deny_anon "anonymous audit insert" "insert into public.activity_log(target_type,action) values('fixture','forged')"
deny_anon "anonymous audit truncate" "truncate public.activity_log"
eq "$(actor identity_ci_anon "" "select count(*) from public.activity_log")" 0 "anonymous cannot read audit"
for role in anon authenticated service_role; do
  for privilege in UPDATE DELETE TRUNCATE REFERENCES TRIGGER; do
    eq "$(root -c "select has_table_privilege('$role','public.activity_log','$privilege')::text")" false "$role lacks audit $privilege"
  done
done
eq "$(root -c "select has_column_privilege('service_role','public.activity_log','action','INSERT')::text")" true "service append payload allowed"
eq "$(root -c "select has_column_privilege('service_role','public.activity_log','created_at','INSERT')::text")" false "service cannot set audit time"
eq "$(root -c "select has_column_privilege('service_role','public.activity_log','id','INSERT')::text")" false "service cannot set audit id"
eq "$(service "insert into public.activity_log(actor_user_id,target_type,target_id,action,metadata) values('$R','profile','$R','fixture_service_append','{}') returning action")" fixture_service_append "trusted application append"
eq "$(reader "$R" "select count(*) from public.activity_log where action='fixture_service_append'")" 1 "active owner sees event"
eq "$(reader "$M" "select count(*) from public.activity_log where action='fixture_service_append'")" 0 "other member cannot see event"
eq "$(reader "$E" "select count(*) from public.activity_log where action='fixture_service_append'")" 1 "active editor retains audit visibility"
eq "$(reader "$A" "select count(*) from public.activity_log where action='fixture_service_append'")" 1 "active admin retains audit visibility"
root -c "update public.profiles set is_active=false where id in ('$R','$E','$A')" >/dev/null
for uid in "$R" "$E" "$A"; do
  eq "$(reader "$uid" "select count(*) from public.activity_log")" 0 "inactive audit read denied"
done
root -c "update public.profiles set is_active=true where id in ('$R','$E','$A')" >/dev/null
deny_service "service audit update" "update public.activity_log set action='forged'"
deny_service "service audit delete" "delete from public.activity_log"
deny_service "service audit truncate" "truncate public.activity_log"
deny_service "service audit backdate" "insert into public.activity_log(actor_user_id,target_type,action,created_at) values('$R','profile','forged',now()-interval '1 day')"
deny_service "service audit ID override" "insert into public.activity_log(id,actor_user_id,target_type,action) values(gen_random_uuid(),'$R','profile','forged')"
# Re-prove real existing owner-executed lifecycle functions after ACL cutover.
U=abcdeabc-1111-4111-8111-abcdef123456
root -c "insert into auth.users(id,email,raw_user_meta_data,email_confirmed_at) values('$U','audit-boundary@invalid.test','{}',now())" >/dev/null
eq "$(root -c "select count(*) from public.activity_log where actor_user_id='$U' and action='reader_registered'")" 1 "trusted signup audit survives"
eq "$(reader "$U" "select public.artales_complete_onboarding_v082('Audit Boundary','audit-boundary')->>'ok'")" true "trusted onboarding succeeds"
eq "$(root -c "select count(*) from public.activity_log where actor_user_id='$U' and action='profile_onboarding_completed'")" 1 "trusted onboarding audit survives"
root -c "insert into public.invites(email,invited_role,token_hash,invited_by_user_id,status,expires_at) values('audit-boundary@invalid.test','member',repeat('9',64),'$A','pending',now()+interval '1 day')" >/dev/null
eq "$(reader "$U" "select public.artales_ensure_profile_after_login_v082()->>'role'")" member "trusted invite acceptance succeeds"
eq "$(root -c "select count(*) from public.activity_log where actor_user_id='$U' and action='invite_accepted'")" 1 "trusted invite audit survives"
eq "$(root -c "select count(*) from public.activity_log where actor_user_id='$U'")" 3 "lifecycle audit history complete for synthetic scenario"
# Test the pre-existing anonymizing FK in a rolled-back synthetic transaction.
eq "$(root -c "begin; delete from auth.users where id='$U'; select count(*) from public.activity_log where actor_user_id is null and target_id='$U' and action='reader_registered'; rollback")" 1 "existing actor anonymization retained"
eq "$(root -c "select count(*) from public.activity_log")" "$((audit_before+4))" "all old rows and trusted new events preserved"
echo ARTALES_A2_AUDIT_BOUNDARY_ISOLATED_PASS
