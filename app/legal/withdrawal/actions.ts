"use server";
import { sendIssuedDocument } from "@/lib/transactionalMailServer";
import { WITHDRAWAL_WEB_OPEN, parseWithdrawalFields, type WithdrawalState } from "@/lib/withdrawalContract";
import { receiveWithdrawal } from "@/lib/withdrawalServer";
export async function submitWithdrawal(_previous: WithdrawalState, form: FormData): Promise<WithdrawalState> {
  if (!WITHDRAWAL_WEB_OPEN) return { status: "unavailable" };
  const fields = parseWithdrawalFields(form);
  if (!fields) return { status: "invalid" };
  const result=await receiveWithdrawal(fields);
  if(result.status==="received")await sendIssuedDocument(result.receipt.id,"withdrawal_acknowledgement");
  return result;
}
