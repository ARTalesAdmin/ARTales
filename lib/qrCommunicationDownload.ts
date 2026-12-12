// Only an owner-authorized and integrity-checked stored document reaches
// this response builder. Do not reconstruct a document from mutable data.
import { type StoredQrDocumentOutcome } from "./qrCommunicationStoredDocument";

const headers={
  "Cache-Control":"private, no-store, max-age=0",
  "Content-Type":"text/plain; charset=utf-8",
  "X-Content-Type-Options":"nosniff","X-Robots-Tag":"noindex, nofollow","Referrer-Policy":"no-referrer",
};
export function storedQrDocumentResponse(result:StoredQrDocumentOutcome,format:"txt"|"print"="txt"):Response{
  if(!result.ok){
    if(result.reason==="not_authenticated")return new Response("Unauthorized",{status:401,headers});
    if(result.reason==="inactive_account")return new Response("Forbidden",{status:403,headers});
    if(result.reason==="document_queued")return new Response("Document is being prepared",{status:409,headers});
    if(result.reason==="unknown_result")return new Response("Document temporarily unavailable",{status:503,headers});
    return new Response("Not found",{status:404,headers});
  }
  const doc=result.document;
  if(format==="print")return printableDocument(doc);
  const bytes=Uint8Array.from(Buffer.from(doc.contentUtf8Hex,"hex"));
  return new Response(bytes,{headers:{...headers,"Content-Disposition":'attachment; filename="'+doc.filename+'"'}});
}

// Read-only print representation of the validated TXT. Browser PDF output
// is a convenience derivative, not a separately archived immutable PDF.
function escapeHtml(text:string):string{
  return text.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;")
    .replace(/"/g,"&quot;").replace(/'/g,"&#39;");
}
function printableDocument(doc:Extract<StoredQrDocumentOutcome,{ok:true}>["document"]):Response{
  const cs=doc.locale==="cs";
  const title=cs?"ARTales – tisková kopie":"ARTales – printable copy";
  const body=escapeHtml(new TextDecoder("utf-8",{fatal:true,ignoreBOM:true}).decode(Buffer.from(doc.contentUtf8Hex,"hex")));
  const instruction=cs
    ?"V nabídce prohlížeče zvolte Tisk (Ctrl+P nebo Cmd+P) a případně Uložit jako PDF. Vypněte záhlaví a zápatí prohlížeče. Původní uložený dokument je soubor TXT."
    :"Use your browser’s Print command (Ctrl+P or Cmd+P) and choose Save as PDF if desired. Disable browser headers and footers. The original stored document is the TXT file.";
  const digestLabel=cs?"SHA-256 původního TXT (nikoli PDF):":"SHA-256 of original TXT (not PDF):";
  const html=`<!doctype html>
<html lang="${doc.locale}"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escapeHtml(title)}</title>
<style>
@page { size: A4; margin: 20mm 18mm; }
* { box-sizing: border-box; }
html { color: #202020; background: #fff; font-family: system-ui, -apple-system, "Segoe UI", Arial, sans-serif; }
body { margin: 0; }
main { max-width: 760px; margin: 32px auto; padding: 0 24px; }
.print-help { padding: 16px; border: 1px solid #ccc; margin-bottom: 28px; font-size: 15px; line-height: 1.5; }
.print-help h1 { font-size: 20px; margin: 0 0 8px; }
.print-help p { margin: 0; }
.document { white-space: pre-wrap; overflow-wrap: anywhere; font-size: 12pt; line-height: 1.45; }
.source-digest { margin-top: 24px; border-top: 1px solid #bbb; padding-top: 12px; font-size: 9pt; overflow-wrap: anywhere; break-inside: avoid; }
@media print {
  main { max-width: none; margin: 0; padding: 0; }
  .print-help { display: none; }
  .document { orphans: 3; widows: 3; }
  html { color: #000; background: #fff; }
}
</style></head><body><main>
<header class="print-help"><h1>${escapeHtml(title)}</h1><p>${escapeHtml(instruction)}</p></header>
<div class="document">${body}</div>
<footer class="source-digest">${escapeHtml(digestLabel)} <span>${escapeHtml(doc.documentSha256)}</span></footer>
</main></body></html>`;
  return new Response(html,{headers:{...headers,"Content-Type":"text/html; charset=utf-8",
    "Content-Security-Policy":"default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    "X-Frame-Options":"DENY"}});
}
