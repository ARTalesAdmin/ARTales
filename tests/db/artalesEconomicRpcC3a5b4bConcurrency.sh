#!/usr/bin/env bash
set -euo pipefail
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == postgres ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Synthetic ASCII copies, one identical race and one conflicting race.
store() {
 local kind="$1" body="$2"
 psql -X -v ON_ERROR_STOP=1 -Atq -c "set role service_role; select public.artales_store_qr_communication_document(id,order_id,recipient_user_id,source_sha256,document_format,encode(convert_to('$body','UTF8'),'hex'),encode(sha256(convert_to('$body','UTF8')),'hex')) from artales_legal_private.qr_communication_queue where locale='en' and kind='$kind';"
}
store seller_acceptance 'CI same document' >"$tmp/a" &
a=$!
store seller_acceptance 'CI same document' >"$tmp/b" &
b=$!
wait "$a";wait "$b"
cmp "$tmp/a" "$tmp/b"
grep -F '"code": "document_materialized"' "$tmp/a" >/dev/null
store verified_payment 'CI first variant' >"$tmp/c" &
c=$!
store verified_payment 'CI second variant' >"$tmp/d" &
d=$!
wait "$c";wait "$d"
[[ "$(grep -hFc '"code": "document_materialized"' "$tmp/c" "$tmp/d" | awk '{s+=$1} END{print s}')" == 1 ]]
[[ "$(grep -hFc '"code": "document_conflict"' "$tmp/c" "$tmp/d" | awk '{s+=$1} END{print s}')" == 1 ]]
psql -X -v ON_ERROR_STOP=1 -c "do \$\$ begin
 if (select count(*) from artales_legal_private.qr_communication_documents)<>4
 or exists(select 1 from artales_legal_private.qr_communication_documents d join artales_legal_private.qr_communication_queue q on q.id=d.queue_id
 where d.source_sha256<>q.source_sha256 or d.document_format<>q.document_format or d.document_sha256<>encode(sha256(d.content_utf8),'hex'))
 then raise exception 'Concurrent materialization cardinality or digest mismatch'; end if;
end \$\$;"
echo 'PASS: concurrent equal writes converge; conflicting writes preserve one immutable first copy'
