"use server";

import { validSender } from "@/lib/customerMail";
import { redirect } from "next/navigation";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { isInboxId } from "@/lib/inboxContract";

function field(form: FormData, key: string) {
  const value = form.get(key);
  return typeof value === "string" ? value.trim() : "";
}

export async function createCaseAction(form: FormData): Promise<void> {
  const actor = await requireAdmin();
  const user = field(form, "user_id");
  const order = field(form, "order_id");
  const request = field(form, "request_id");
  const description = field(form, "description");
  if (!isInboxId(user)) redirect("/member/admin/customers");
  const location = "/member/admin/customers/" + user;
  const failure = location + (isInboxId(order) ? "?order=" + order + "&error=" : "?error=");
  if (!isInboxId(request) || (order && !isInboxId(order)) || !description || description.length > 2000)
    redirect(failure + "invalid");
  const { data, error } = await createAdminClient().rpc("artales_create_customer_case", {
    p_actor: actor.id,
    p_request: request,
    p_user: user,
    p_order: order || null,
    p_category: field(form, "category"),
    p_description: description,
  });
  if (error || !isInboxId(data))
    redirect(failure + (error?.message === "order_case_exists" ? "order_case_exists" : "unconfirmed"));
  redirect(location + "/cases/" + data);
}

export async function appendCaseEventAction(form: FormData): Promise<void> {
  const actor = await requireAdmin();
  const user = field(form, "user_id"),
    item = field(form, "case_id"),
    request = field(form, "request_id");
  if (!isInboxId(user) || !isInboxId(item)) redirect("/member/admin/customers");
  const location = "/member/admin/customers/" + user + "/cases/" + item;
  const revision = Number(field(form, "revision"));
  const kind = field(form, "kind"),
    note = field(form, "note");
  const sender = field(form, "sender_alias").toLowerCase();
  if (kind === "email" ? !validSender(sender) : !!sender) redirect(location + "?error=invalid_sender");
  const amount = field(form, "amount");
  const normalized = amount.replace(",", ".");
  const minor =
    amount && /^\d{1,7}(\.\d{1,2})?$/.test(normalized) ? Math.round(Number(normalized) * 100) : null;
  if (
    !isInboxId(request) ||
    !field(form, "revision") ||
    !Number.isInteger(revision) ||
    revision < 0 ||
    !note ||
    note.length > 6000 ||
    field(form, "attested") !== "yes" ||
    (kind === "refund" && (!minor || minor <= 0))
  )
    redirect(location + "?error=invalid");
  const { data, error } = await createAdminClient().rpc("artales_append_customer_case_event", {
    p_actor: actor.id,
    p_request: request,
    p_user: user,
    p_case: item,
    p_revision: revision,
    p_kind: kind,
    p_note: note,
    p_ref: field(form, "reference") || null,
    p_subject: field(form, "subject") || null,
    p_status: field(form, "status") || null,
    p_amount: minor,
    p_currency: field(form, "currency") || null,
    p_date: field(form, "occurred_on") || null,
    p_attested: true,
    p_sender: sender || null,
  });
  if (error || !isInboxId(data)) {
    const known = [
      "stale_case",
      "case_closed",
      "economic_review_pending",
      "withdrawal_hold_pending",
      "recipient_unavailable",
      "request_conflict",
      "external_evidence_required",
    ];
    const reason =
      error?.code === "23505"
        ? "duplicate"
        : known.includes(error?.message ?? "")
          ? error!.message
          : "unconfirmed";
    redirect(location + "?error=" + encodeURIComponent(reason));
  }
  if (kind === "inbox" && data !== request) redirect(location + "?error=inbox_duplicate");
  redirect(location + "?saved=" + data);
}

export async function attachWithdrawalAction(form: FormData): Promise<void> {
  const actor = await requireAdmin();
  const notice=field(form,"notice_id"), user=field(form,"user_id"), order=field(form,"order_id"), item=field(form,"case_id");
  const path="/member/admin/customers/cases?withdrawal=1";
  if (!isInboxId(notice)||!isInboxId(user)||(order&&!isInboxId(order))||(item&&!isInboxId(item))||field(form,"attested")!=="yes") redirect(path+"&error=invalid");
  const {data,error}=await createAdminClient().rpc("artales_attach_withdrawal",{ p_actor:actor.id,p_notice:notice,p_user:user,p_order:order||null,p_case:item||null });
  if (error||!isInboxId(data)) redirect(path+"&error=unconfirmed");
  redirect(`/member/admin/customers/${user}/cases/${data}`);
}
