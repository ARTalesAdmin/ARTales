"use server";
import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { requireAccountProfile } from "@/lib/account";
import { isInboxId } from "@/lib/inboxContract";
import { markInboxRead } from "@/lib/inboxServer";

export async function markInboxReadAction(formData:FormData):Promise<void>{
  await requireAccountProfile();
  const messageId=formData.get("message_id");
  if(!isInboxId(messageId))redirect("/account/inbox?error=read_unconfirmed");
  try{
    await markInboxRead(messageId);
  }catch{
    redirect("/account/inbox?error=read_unconfirmed");
  }
  revalidatePath("/account","layout");
}
