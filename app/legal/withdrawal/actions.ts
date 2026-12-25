"use server";
import { WITHDRAWAL_WEB_OPEN, parseWithdrawalFields, type WithdrawalState } from "@/lib/withdrawalContract";
import { receiveWithdrawal } from "@/lib/withdrawalServer";
export async function submitWithdrawal(_previous: WithdrawalState, form: FormData): Promise<WithdrawalState> {
  if (!WITHDRAWAL_WEB_OPEN) return { status: "unavailable" };
  const fields = parseWithdrawalFields(form);
  return fields ? receiveWithdrawal(fields) : { status: "invalid" };
}
