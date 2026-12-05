#!/usr/bin/env bash
# Only a dedicated disposable PG17 fixture, never a provider database.
set -euo pipefail
[[ "${ARTALES_LOCAL_PG17_ONLY:-}" == 1 && "$PGHOST" == 127.0.0.1 && "$PGDATABASE" == artales_media_fixture && "$#" == 1 && -f "$1" ]] || exit 2
root(){ PGPASSWORD=ci-root-only psql -X -qAt -v ON_ERROR_STOP=1 -U postgres "$@"; }
actor(){ local login="$1" uid="$2" operation="$3" query="$4"; PGPASSWORD=ci-media-only psql -X -qAt -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -U "$login" -c "SET request.jwt.claim.sub='$uid'; SET storage.operation='$operation'; $query"; }
eq(){ [[ "$1" == "$2" ]] || { echo "FAIL: $3 expected '$2' got '$1'" >&2; exit 1; }; echo "PASS: $3"; }
deny(){ local label="$1" out; shift; if out=$("$@" 2>&1); then echo "FAIL expected denial $label" >&2; exit 1; fi; [[ "$out" == *42501* ]] || { echo "FAIL unexpected SQLSTATE: $out" >&2; exit 1; }; echo "PASS denied: $label"; }
A=11111111-1111-4111-8111-111111111111
E=22222222-2222-4222-8222-222222222222
R=33333333-3333-4333-8333-333333333333
M=44444444-4444-4444-8444-444444444444
I=55555555-5555-4555-8555-555555555555
J=66666666-6666-4666-8666-666666666666
X=ffffffff-ffff-4fff-8fff-ffffffffffff
Q="select count(*) from storage.objects where bucket_id='artales-images'"
NAMES="select string_agg(metadata,',' order by metadata) from storage.objects where bucket_id='artales-images'"
PUBLIC=public-author,public-collection,public-work
root -f tests/db/artalesMediaStorageFixture.sql >/dev/null
# Fingerprint DML, unrelated policies, bucket configuration and all data.
policies(){ root -c "select md5(coalesce(string_agg(to_jsonb(p)::text,E'\\n' order by policyname),'')) from pg_policies p where schemaname='storage' and tablename='objects' and policyname not in ('Public can read ARTales images','Public can download published ARTales catalogue images','Active editors can read ARTales images')"; }
objects(){ root -c "select md5(string_agg(to_jsonb(o)::text,E'\\n' order by bucket_id,name)) from storage.objects o"; }
buckets(){ root -c "select md5(string_agg(to_jsonb(b)::text,E'\\n' order by id)) from storage.buckets b"; }
POLICIES=$(policies); OBJECTS=$(objects); BUCKETS=$(buckets)
eq "$(actor anon '' object.get_authenticated "$Q")" 9 "pre-cutover exposure"
root -1 -f "$1" >/dev/null
eq "$(policies)" "$POLICIES" "write and unrelated policies unchanged"
eq "$(objects)" "$OBJECTS" "object records unchanged"
eq "$(buckets)" "$BUCKETS" "bucket configuration unchanged"
eq "$(root -c "select relrowsecurity from pg_class where oid='storage.objects'::regclass")" t "RLS enabled"
for op in object.get_authenticated storage.object.get_authenticated object.get_authenticated_info; do
  eq "$(actor anon '' "$op" "$NAMES")" "$PUBLIC" "anonymous catalogue exact reference $op"
  for uid in "$R" "$M" "$I" "$J" "$X"; do
    eq "$(actor authenticated "$uid" "$op" "$NAMES")" "$PUBLIC" "nonstaff catalogue $uid $op"
  done
done
# No direct list or sign; the fixture manually simulates operation context.
for op in '' object.list object.sign object.sign_many object.get_public object.update; do
  eq "$(actor anon '' "$op" "$Q")" 0 "anon denied non-download operation '$op'"
  eq "$(actor authenticated "$R" "$op" "$Q")" 0 "reader denied non-download operation '$op'"
done
for uid in "$A" "$E"; do
  eq "$(actor authenticated "$uid" object.list "$Q")" 9 "active staff recovery/list"
  eq "$(actor authenticated "$uid" object.get_authenticated "$Q")" 9 "active staff preview"
  eq "$(actor authenticated "$uid" object.update "begin; update storage.objects set metadata='staff-updated' where bucket_id='artales-images' and name='works/draft/cover/b.png' returning metadata; rollback")" staff-updated "active staff update"
  eq "$(actor authenticated "$uid" object.upload "begin; insert into storage.objects values('artales-images','works/new/cover/new.png','staff-new') returning metadata; rollback")" staff-new "active staff upload"
  eq "$(actor authenticated "$uid" object.upload "begin; insert into storage.objects values('artales-images','works/draft/cover/b.png','staff-upsert') on conflict(bucket_id,name) do update set metadata=excluded.metadata returning metadata; rollback")" staff-upsert "active staff upsert"
  eq "$(actor authenticated "$uid" object.delete "begin; delete from storage.objects where bucket_id='artales-images' and name='works/draft/cover/b.png' returning metadata; rollback")" draft-work "active staff delete capability preserved (fixture only)"
done
for uid in "$R" "$M" "$I" "$J" "$X"; do
  deny "nonstaff upload" actor authenticated "$uid" object.upload "insert into storage.objects values('artales-images','works/new/cover/new.png','forbidden')"
  eq "$(actor authenticated "$uid" object.update "update storage.objects set metadata='forbidden' where bucket_id='artales-images' returning metadata")" "" "nonstaff update denied"
  eq "$(actor authenticated "$uid" object.delete "delete from storage.objects where bucket_id='artales-images' returning metadata")" "" "nonstaff delete denied"
done
deny "anon upload" actor anon '' object.upload "insert into storage.objects values('artales-images','works/new/cover/new.png','forbidden')"
eq "$(actor anon '' object.get_authenticated "select count(*) from storage.objects where bucket_id<>'artales-images'")" 0 "same-key other buckets denied"
eq "$(actor authenticated "$A" object.get_authenticated "select count(*) from storage.objects where bucket_id='artales-raw-snapshots'")" 1 "existing snapshot policy preserved"
eq "$(actor authenticated "$E" object.get_authenticated "select count(*) from storage.objects where bucket_id='artales-raw-snapshots'")" 0 "snapshot editor denial preserved"
eq "$(actor service_role '' object.get_authenticated "$Q")" 9 "service role delivery capability preserved; application gate remains required"
# Visibility changes take effect at the DB policy immediately (not CDN revocation).
root -c "update public.works set status='draft' where id=1; update public.authors set is_public_visible=false where id=1; update public.collections set is_public_visible=false where id=1" >/dev/null
eq "$(actor anon '' object.get_authenticated "$Q")" 0 "withdrawn catalogue denied"
root -c "update public.works set status='published' where id=1; update public.authors set is_public_visible=true where id=1; update public.collections set is_public_visible=true where id=1; update public.profiles set is_active=false where id='$E'" >/dev/null
eq "$(actor anon '' object.get_authenticated "$NAMES")" "$PUBLIC" "republished references visible"
eq "$(actor authenticated "$E" object.list "$Q")" 0 "deactivated editor recovery denied"
eq "$(actor authenticated "$E" object.get_authenticated "$NAMES")" "$PUBLIC" "deactivated editor only catalogue"
eq "$(objects)" "$OBJECTS" "all synthetic object records preserved"
eq "$(buckets)" "$BUCKETS" "bucket public flag not changed by SQL"
echo ARTALES_B2_STORAGE_POLICY_ISOLATED_PASS
