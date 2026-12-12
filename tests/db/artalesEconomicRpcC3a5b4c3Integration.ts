// Real synthetic PG17 source -> application processor -> real PG17 store
// -> application readback. CI uses fixed SQL and files as a typed transport;
// no database credentials, shell execution or dynamic SQL in this module.
import assert from "node:assert/strict";
import { readFileSync,writeFileSync } from "node:fs";
import { parseQrDocumentPage,processQrDocumentBatch,type QrDocumentBatchPort } from "../../lib/qrCommunicationBatch";
import { type QrDocumentStoreInput,type QrDocumentWorkOutcome } from "../../lib/qrCommunicationProcessor";
import { materializeQrCommunicationV1 } from "../../lib/qrCommunicationMaterialization";
import { parseStoredQrDocument } from "../../lib/qrCommunicationStoredDocument";
import { parseQrSellerAcceptance,parseQrPaymentReceipt,renderQrSellerAcceptanceV1,renderQrPaymentReceiptV1 } from "../../lib/qrOrderDocuments";

const root=".ci-qr-materialization/";
function obj(raw:unknown):Record<string,unknown>{
  assert.ok(raw&&typeof raw==="object"&&!Array.isArray(raw));
  return raw as Record<string,unknown>;
}
function load(name:string):Record<string,unknown>{
  return obj(JSON.parse(readFileSync(root+name,"utf8")));
}
function index(raw:unknown):Map<string,Record<string,unknown>>{
  assert.ok(Array.isArray(raw));assert.equal(raw.length,4);
  const items=new Map<string,Record<string,unknown>>();
  for(const entry of raw){
    const row=obj(entry);assert.equal(typeof row.queue_id,"string");
    const id=String(row.queue_id);assert.ok(!items.has(id));items.set(id,row);
  }
  return items;
}
function csv(value:string){return '"'+value.replaceAll('"','""')+'"';}
async function main(){
  assert.equal(process.env.CI,"true");
  assert.equal(process.env.ARTALES_CI_QR_RENDER,"1");
  const mode=process.argv[2];assert.ok(mode==="prepare"||mode==="verify");
  const fixture=load("sources.json"),page=parseQrDocumentPage(fixture.page,20,null);
  assert.ok(page);assert.equal(page.items.length,4);assert.equal(page.next,null);
  const evidence=index(fixture.evidence),variants=new Set<string>();
  const expected=new Map<string,QrDocumentStoreInput>();
  for(const item of page.items){
    const row=evidence.get(item.queueId);assert.ok(row);
    assert.deepEqual(row.before,{ok:false,code:"document_queued"});
    const m=materializeQrCommunicationV1(row.source,item);assert.ok(m.ok);
    const d=m.document;variants.add(d.kind+":"+d.locale);
    let original:string;
    if(d.kind==="seller_acceptance"){
      const p=parseQrSellerAcceptance(row.authority,item.orderId);assert.ok(p.ok);
      original=renderQrSellerAcceptanceV1(p.acceptance);
    }else{
      const p=parseQrPaymentReceipt(row.authority,item.orderId);assert.ok(p.ok);
      original=renderQrPaymentReceiptV1(p.receipt);
    }
    assert.equal(d.contentUtf8Hex,Buffer.from(original,"utf8").toString("hex"));
    expected.set(item.queueId,{p_queue_id:item.queueId,p_order_id:item.orderId,
      p_recipient_user_id:item.recipientUserId,p_source_sha256:d.sourceSha256,
      p_document_format:d.documentFormat,p_content_utf8_hex:d.contentUtf8Hex,p_document_sha256:d.documentSha256});
  }
  assert.deepEqual([...variants].sort(),["seller_acceptance:cs","seller_acceptance:en","verified_payment:cs","verified_payment:en"]);
  const committed=mode==="verify"?load("stored.json"):null;
  const results=committed?index(committed.results):null;
  const captured:QrDocumentStoreInput[]=[];
  const port:QrDocumentBatchPort={
    async list(limit,after){assert.equal(limit,20);assert.equal(after,null);return fixture.page;},
    async read(id){const row=evidence.get(id);assert.ok(row);return row.source;},
    async store(input){
      assert.deepEqual(input,expected.get(input.p_queue_id));
      captured.push(input);
      // Before SQL applies the typed input there is deliberately no success
      // acknowledgement. The verify phase replays the actual committed one.
      return results?.get(input.p_queue_id)?.ack??null;
    },
  };
  const batch=await processQrDocumentBatch(20,null,port);
  assert.ok(batch.ok);assert.equal(batch.attempted,4);assert.equal(batch.next,null);
  assert.equal(captured.length,4);
  assert.equal(new Set(captured.map(i=>i.p_queue_id)).size,4);
  if(mode==="prepare"){
    assert.equal(batch.materialized,0);assert.equal(batch.unconfirmed,4);
    assert.ok(batch.results.every(r=>!r.outcome.ok&&r.outcome.reason==="unknown_result"));
    writeFileSync(root+"inputs.csv",captured.map(i=>csv(JSON.stringify(i))).join("\n")+"\n","utf8");
    console.log("PASS: actual PG17 evidence -> V1 processor, four exact store inputs; no success before commit");
    return;
  }
  assert.ok(committed&&results);
  assert.equal(batch.materialized,4);assert.equal(batch.unconfirmed,0);
  for(const item of page.items){
    const row:Record<string,unknown>|undefined=results.get(item.queueId);
    const want:QrDocumentStoreInput|undefined=expected.get(item.queueId);
    assert.ok(row&&want);
    const kind=want.p_document_format==="artales-qr-seller-acceptance-v1"?"seller-acceptance":"payment-receipt";
    const parsed=parseStoredQrDocument(row.owned,item.orderId,kind);
    assert.ok(parsed.ok);
    assert.equal(parsed.document.queueId,item.queueId);
    assert.equal(parsed.document.contentUtf8Hex,want.p_content_utf8_hex);
    assert.equal(parsed.document.documentSha256,want.p_document_sha256);
    assert.equal(parsed.document.sourceSha256,want.p_source_sha256);
    const outcome:QrDocumentWorkOutcome|undefined=batch.results.find(r=>r.queueId===item.queueId)?.outcome;
    assert.ok(outcome?.ok);
    assert.equal(parsed.document.materializedAt,outcome.materializedAt);
    assert.deepEqual(row.other,{ok:false,code:"order_not_found"});
  }
  assert.deepEqual(committed.pending,{ok:true,has_more:false,items:[]});
  console.log("PASS: four actual CS/EN rendered documents persisted, replayed and read back byte-for-byte; queue drained");
}
main().catch(error=>{console.error(error);process.exitCode=1;});
