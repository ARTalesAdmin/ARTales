"use server";
import {redirect} from "next/navigation";
import {requireAdmin} from "@/lib/guards";
import {isInboxId} from "@/lib/inboxContract";
import {isCareKind,parseCareObservedAt} from "@/lib/customerCareContract";
import {recordCustomerCare} from "@/lib/customerCareServer";
export async function recordCareAction(formData:FormData):Promise<void>{
  const actor=await requireAdmin();
  const taskId=formData.get("task_id"),eventId=formData.get("event_id"),kind=formData.get("kind"),rawRevision=formData.get("revision");
  if(!isInboxId(taskId))redirect("/member/admin/customer-care?error=invalid");
  const href=`/member/admin/customer-care/${taskId}`;
  if(!isInboxId(eventId)||!isCareKind(kind)||typeof rawRevision!=="string"||!/^\d+$/.test(rawRevision)||!Number.isSafeInteger(Number(rawRevision)))redirect(href+"?error=invalid");
  const reference=kind==="prepared"?null:String(formData.get("evidence_ref")??"").trim();
  const observedAt=kind==="prepared"?null:parseCareObservedAt(formData.get("observed_at"));
  if(kind!=="prepared"&&(!reference||!/^[A-Za-z0-9._:-]{8,100}$/.test(reference)||!observedAt||formData.get("attested")!=="yes"))redirect(href+"?error=invalid");
  try{await recordCustomerCare({actorId:actor.id,taskId,eventId,kind,revision:Number(rawRevision),reference,observedAt});}
  catch{redirect(href+"?error=unconfirmed");}
  redirect(href+"?success=recorded");
}
