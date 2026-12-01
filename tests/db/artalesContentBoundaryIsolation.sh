#!/usr/bin/env bash
# Run only after A2 isolated fixture and tests. Never connects to production.
set -euo pipefail
[[ "$PGHOST" == 127.0.0.1 && "$PGDATABASE" == postgres && "$#" == 1 && -f "$1" ]] || exit 2
root(){ PGPASSWORD=ci-root-only psql -X -qAt -v ON_ERROR_STOP=1 -U postgres "$@"; }
actor(){ local login="$1" uid="$2" query="$3"; PGPASSWORD=ci-actor-only psql -X -qAt -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -U "$login" -c "SET request.jwt.claim.sub='$uid'; $query"; }
reader(){ actor identity_ci_reader "$1" "$2"; }
anon(){ actor identity_ci_anon "" "$1"; }
service(){ root -c "SET ROLE service_role; $1"; }
eq(){ [[ "$1" == "$2" ]] || { echo "FAIL: $3 expected '$2' got '$1'" >&2; exit 1; }; echo "PASS: $3"; }
deny(){ local label="$1" out; shift; if out=$("$@" 2>&1); then echo "FAIL expected denial $label" >&2; exit 1; fi; [[ "$out" == *42501* ]] || { echo "FAIL unexpected SQLSTATE: $out" >&2; exit 1; }; echo "PASS denied: $label"; }
A=11111111-1111-4111-8111-111111111111
E=22222222-2222-4222-8222-222222222222
R=33333333-3333-4333-8333-333333333333
M=44444444-4444-4444-8444-444444444444
X=ffffffff-ffff-4fff-8fff-ffffffffffff
root -f tests/db/artalesContentBoundaryFixture.sql >/dev/null
# Demonstrate the exact pre-cutover exposure using synthetic text only.
eq "$(anon "select content from public.works")" SYNTHETIC_PROTECTED_TEXT "anonymous legacy text baseline"
eq "$(anon "select count(*) from public.work_content_block_batches")" 1 "anonymous batch baseline"
eq "$(anon "select count(*) from public.artales_semantic_publications")" 1 "anonymous semantic release baseline"
eq "$(anon "select term from public.artales_work_typography_rules")" SYNTHETIC_UNPUBLISHED_TERM "anonymous typography baseline"
root -1 -f "$1" >/dev/null

eq "$(anon "select title from public.works")" public "anonymous published catalogue intact"
eq "$(reader "$X" "select title from public.works")" public "missing profile still sees catalogue"
for col in content content_blocks cover_image_request isbn_note edition_note_internal; do
  deny "anonymous $col" anon "select $col from public.works"
  deny "anonymous filter $col" anon "select id from public.works where $col is not null"
  for uid in "$R" "$M" "$E" "$A" "$X"; do
    deny "authenticated $col" reader "$uid" "select $col from public.works"
  done
done
deny "anonymous wildcard" anon "select * from public.works"
deny "authenticated wildcard" reader "$R" "select * from public.works"
deny "authenticated order by secret" reader "$R" "select id from public.works order by content"
deny "staff returning secret" reader "$E" "update public.works set content='never' where status='published' returning content"
deny "anonymous batch direct read" anon "select blocks from public.work_content_block_batches"
deny "anonymous revision direct read" anon "select semantic_revision from public.artales_semantic_publications"
deny "anonymous protected terms" anon "select term from public.artales_work_typography_rules"
for uid in "$R" "$M" "$X"; do
  eq "$(reader "$uid" "select count(id) from public.works")" 1 "nonstaff catalogue"
  eq "$(reader "$uid" "select count(*) from public.work_content_block_batches")" 0 "nonstaff batches hidden"
  eq "$(reader "$uid" "select count(*) from public.artales_semantic_publications")" 0 "nonstaff revisions hidden"
  eq "$(reader "$uid" "select count(*) from public.artales_work_typography_rules")" 0 "nonstaff typography hidden"
  eq "$(reader "$uid" "update public.works set content='forbidden' where status='published' returning title")" "" "nonstaff content update denied"
  deny "nonstaff batch insert" reader "$uid" "insert into public.work_content_block_batches(work_id) select id from public.works where status='published'"
done
for uid in "$E" "$A"; do
  eq "$(reader "$uid" "select count(id) from public.works")" 2 "active staff work listing"
  eq "$(reader "$uid" "select count(*) from public.work_content_block_batches")" 2 "active staff batch reads"
  eq "$(reader "$uid" "select count(*) from public.artales_semantic_publications")" 1 "active staff published revision reads"
  eq "$(reader "$uid" "select count(*) from public.artales_work_typography_rules")" 2 "active staff typography reads"
  eq "$(reader "$uid" "begin; update public.works set content='updated' where status='draft' returning title; rollback")" private "active staff content update and metadata returning"
  eq "$(reader "$uid" "begin; insert into public.works(title,content) values('staff-insert','new') returning title; rollback")" staff-insert "active staff create"
  eq "$(reader "$uid" "begin; insert into public.work_content_block_batches(work_id,blocks,block_count) select id,'[]',0 from public.works where status='draft' returning block_count; rollback")" 0 "active staff batch insert"
  root -c "update public.profiles set is_active=false where id='$uid'" >/dev/null
  eq "$(reader "$uid" "select count(id) from public.works")" 1 "inactive staff public catalogue only"
  eq "$(reader "$uid" "select count(*) from public.work_content_block_batches")" 0 "inactive staff batches denied"
  eq "$(reader "$uid" "select count(*) from public.artales_semantic_publications")" 0 "inactive staff revisions denied"
  eq "$(reader "$uid" "select count(*) from public.artales_work_typography_rules")" 0 "inactive staff terms denied"
  eq "$(reader "$uid" "update public.works set content='forbidden' where status='published' returning title")" "" "inactive staff content write denied"
  root -c "update public.profiles set is_active=true where id='$uid'" >/dev/null
done
eq "$(service "select content from public.works where status='published'")" SYNTHETIC_PROTECTED_TEXT "trusted published legacy source retained"
eq "$(service "select count(*) from public.work_content_block_batches b join public.works w on w.id=b.work_id where w.status='published'")" 1 "trusted published batch projection retained"
eq "$(service "select count(*) from public.artales_semantic_publications p join public.works w on w.id=p.work_id where w.status='published'")" 1 "trusted published semantic source retained"
eq "$(service "select count(*) from public.artales_work_typography_rules")" 2 "trusted typography source retained"
eq "$(service "select count(*) from public.works where content='SYNTHETIC_PROTECTED_TEXT'")" 2 "no source content loss"
echo ARTALES_B1_B2_CONTENT_BOUNDARY_ISOLATED_PASS
