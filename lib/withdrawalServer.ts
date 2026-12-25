import "server-only";
import { createHash } from "node:crypto";
import { getCurrentProfile } from "@/lib/auth";
import { createAdminClient } from "@/lib/supabase/admin";
import { requireAdmin } from "@/lib/guards";
import { isInboxId } from "@/lib/inboxContract";
import type { WithdrawalFields, WithdrawalReceipt, WithdrawalState } from "@/lib/withdrawalContract";

function parseReceipt(value: unknown, requestId: string): WithdrawalReceipt | null {
  if (!value || typeof value !== "object") return null;
  const r = value as Record<string, unknown>;
  if (r.id !== requestId || typeof r.received_at !== "string" || !Number.isFinite(Date.parse(r.received_at)) ||
    typeof r.acknowledgement !== "string" || !r.acknowledgement || r.acknowledgement.length > 4000 || typeof r.sha256 !== "string" ||
    createHash("sha256").update(r.acknowledgement,"utf8").digest("hex") !== r.sha256) return null;
  return { id: requestId, received_at: r.received_at, acknowledgement: r.acknowledgement, sha256: r.sha256 };
}
export async function receiveWithdrawal(fields: WithdrawalFields): Promise<WithdrawalState> {
  try {
    const profile = await getCurrentProfile();
    const { data, error } = await createAdminClient().rpc("artales_receive_withdrawal", {
      p_request: fields.requestId, p_actor: profile?.id ?? null, p_name: fields.name, p_contract: fields.contract, p_email: fields.email, p_locale: fields.locale,
    });
    const receipt = error ? null : parseReceipt(data, fields.requestId);
    return receipt ? { status: "received", receipt } : { status: "unconfirmed" };
  } catch { return { status: "unconfirmed" }; }
}
export type AdminWithdrawal = { id: string; submitted_at: string; customer_name: string; contract_reference: string; acknowledgement_email: string; locale: string; acknowledgement: string; acknowledgement_sha256: string; submitted_by: string | null; link_method: string | null; order_id: string | null };
export async function listAdminWithdrawals(caseId: string | null, page = 1): Promise<{ total: number; items: AdminWithdrawal[] } | null> {
  const actor = await requireAdmin();
  if (caseId !== null && !isInboxId(caseId)) return null;
  try {
    const { data, error } = await createAdminClient().rpc("artales_admin_withdrawals", { p_actor: actor.id, p_case: caseId, p_page: page });
    if (error || !data || !Number.isSafeInteger(data.total) || data.total < 0 || !Array.isArray(data.items)) return null;
    if (data.items.some((x: AdminWithdrawal) => !x || !isInboxId(x.id) || typeof x.acknowledgement !== "string" || !Number.isFinite(Date.parse(x.submitted_at)) || createHash("sha256").update(x.acknowledgement,"utf8").digest("hex") !== x.acknowledgement_sha256)) return null;
    return { total: data.total, items: data.items };
  } catch { return null; }
}
