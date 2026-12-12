// Only an owner-authorized and integrity-checked stored document reaches
// this response builder. Do not reconstruct a document from mutable data.
import { type StoredQrDocumentOutcome } from "./qrCommunicationStoredDocument";

const headers={
  "Cache-Control":"private, no-store, max-age=0",
  "Content-Type":"text/plain; charset=utf-8",
  "X-Content-Type-Options":"nosniff","X-Robots-Tag":"noindex, nofollow","Referrer-Policy":"no-referrer",
};
export function storedQrDocumentResponse(result:StoredQrDocumentOutcome):Response{
  if(!result.ok){
    if(result.reason==="not_authenticated")return new Response("Unauthorized",{status:401,headers});
    if(result.reason==="inactive_account")return new Response("Forbidden",{status:403,headers});
    if(result.reason==="document_queued")return new Response("Document is being prepared",{status:409,headers});
    if(result.reason==="unknown_result")return new Response("Document temporarily unavailable",{status:503,headers});
    return new Response("Not found",{status:404,headers});
  }
  const doc=result.document;
  const bytes=Uint8Array.from(Buffer.from(doc.contentUtf8Hex,"hex"));
  return new Response(bytes,{headers:{...headers,"Content-Disposition":'attachment; filename="'+doc.filename+'"'}});
}
