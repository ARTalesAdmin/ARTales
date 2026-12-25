import "server-only";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { isInboxId } from "@/lib/inboxContract";
import { parseWithdrawalEconomics } from "./withdrawalEconomics";

export async function readWithdrawalEconomics(caseId:string) {
  const actor=await requireAdmin();
  if(!isInboxId(caseId)) return null;
  try {
    const {data,error}=await createAdminClient().rpc("artales_read_withdrawal_economics",{p_actor:actor.id,p_case:caseId});
    return error?null:parseWithdrawalEconomics(data);
  }catch{return null;}
}
