import { createHash } from "node:crypto";
import { adminMailRows } from "@/lib/transactionalMailServer";
import { isMailId,isMailKind } from "@/lib/transactionalMail";
export const dynamic="force-dynamic";
export async function GET(request:Request){
  const url=new URL(request.url),reference=url.searchParams.get("reference"),kind=url.searchParams.get("kind");
  if(!isMailId(reference)||!isMailKind(kind))return new Response(null,{status:404});
  const rows=await adminMailRows(1,reference,kind);
  if(!rows)return new Response(null,{status:503});
  const r=rows[0];
  if(!r||r.reference!==reference||r.kind!==kind||typeof r.content!=="string"||
    createHash("sha256").update(r.content,"utf8").digest("hex")!==r.sha256)return new Response(null,{status:404});
  return new Response(r.content,{headers:{"Content-Type":"text/plain; charset=utf-8",
    "Content-Disposition":'attachment; filename="artales-'+kind+"-"+reference+'.txt"',
    "Cache-Control":"private, no-store","X-Content-Type-Options":"nosniff"}});
}
