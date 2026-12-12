"use server";
import {redirect} from "next/navigation";
import {revalidatePath} from "next/cache";
import {isInboxId} from "@/lib/inboxContract";
import {isChoice} from "@/lib/reconciliationContract";
import {recordOwnChoice} from "@/lib/reconciliationServer";
import {requireAccountProfile} from "@/lib/account";
export async function chooseReconciliationAction(formData:FormData):Promise<void>{
 await requireAccountProfile();
 const id=formData.get("offer_id"),choice=formData.get("choice");
 if(!isInboxId(id)||!isChoice(choice)||formData.get("confirmed")!=="yes")redirect("/account/inbox/reconciliation?error=invalid");
 try{await recordOwnChoice(id,choice);}catch{redirect("/account/inbox/reconciliation?error=unconfirmed");}
 revalidatePath("/account","layout");
 redirect("/account/inbox/reconciliation?success=recorded");
}
