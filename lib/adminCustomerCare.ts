import "server-only";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { readWalletTotals } from "@/lib/walletEconomicServer";
import { listManualQrAdminOrders } from "@/lib/manualQrAdmin";
import { isInboxId } from "@/lib/inboxContract";

export const caseCategories = {
  payment: "Platba",
  credit: "AT / členství",
  refund: "Refundace / odstoupení",
  account: "Účet",
  technical: "Technický problém",
  content: "Obsah",
  other: "Jiné",
} as const;
export const caseStates = {
  open: "Otevřený",
  waiting_customer: "Čeká na zákazníka",
  waiting_manual: "Čeká na ruční krok",
  waiting_feature: "Čeká na dostupnou funkci",
  closed: "Uzavřený (evidence)",
} as const;
export const customerColumns =
  "id,email,display_name,handle,role,is_active,created_at,preferred_locale,preferred_contact_channel,profile_completed_at";
export const caseColumns =
  "id,user_id,order_id,category,description,status,revision,created_at,updated_at,created_by";
export const pageSize = 25;

export function safePage(value?: string) {
  const n = Number(value);
  return Number.isInteger(n) && n > 0 && n <= 100000 ? n : 1;
}
export function displayDate(value: string | null | undefined) {
  return value ? new Date(value).toLocaleString("cs-CZ", { timeZone: "Europe/Prague" }) : "—";
}
export function caseCategory(value: string) {
  return caseCategories[value as keyof typeof caseCategories] ?? value;
}
export function caseState(value: string) {
  return caseStates[value as keyof typeof caseStates] ?? value;
}

export async function listCustomers(q: string, status: string, page: number) {
  await requireAdmin();
  const db = createAdminClient();
  let query = db.from("profiles").select(customerColumns, { count: "exact" });
  if (status === "active" || status === "inactive") query = query.eq("is_active", status === "active");
  if (q) {
    if (/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(q)) query = query.eq("id", q);
    else {
      // Only a narrow literal search alphabet, no raw PostgREST filter syntax.
      if (q.length > 100 || !/^[\p{L}\p{N}\s@.+_-]+$/u.test(q))
        return { data: null, count: null, error: "Nepodporovaný vyhledávací výraz." };
      const pattern = "%" + q.replaceAll("_", "\\_") + "%";
      query = query.or(
        ["email", "display_name", "handle"].map((column) => column + '.ilike."' + pattern + '"').join(","),
      );
    }
  }
  const result = await query
    .order("created_at", { ascending: false })
    .order("id")
    .range((page - 1) * pageSize, page * pageSize - 1);
  return {
    data: result.error ? null : result.data,
    count: result.count,
    error: result.error ? "Seznam zákazníků není dostupný." : null,
  };
}

export async function readCustomer(id: string) {
  await requireAdmin();
  if (!isInboxId(id)) return null;
  const { data, error } = await createAdminClient()
    .from("profiles")
    .select(customerColumns)
    .eq("id", id)
    .maybeSingle();
  if (error) throw new Error("Zákaznický profil není dostupný.");
  return data;
}

export type HistoryPages = {
  ledger: number;
  entitlements: number;
  orders: number;
  messages: number;
  cases: number;
};
export async function readSelectedOrder(userId: string, order: unknown) {
  await requireAdmin();
  if (!isInboxId(userId) || !isInboxId(order)) return null;
  const { data, error } = await createAdminClient()
    .from("orders")
    .select("id,created_at,currency,total_amount_cents")
    .eq("user_id", userId)
    .eq("id", order)
    .maybeSingle();
  return error ? null : data;
}

export async function readCustomerDetails(
  id: string,
  pages: HistoryPages = { ledger: 1, entitlements: 1, orders: 1, messages: 1, cases: 1 },
) {
  const profile = await readCustomer(id);
  if (!profile) return null;
  const db = createAdminClient();
  const [wallet, ledger, entitlements, orders, qr, messages, cases] = await Promise.all([
    profile.is_active ? readWalletTotals(id).catch(() => null) : Promise.resolve(null),
    db
      .from("reader_credit_ledger")
      .select("id,amount,credit_type,source,note,created_at", { count: "exact" })
      .eq("user_id", id)
      .order("created_at", { ascending: false })
      .order("id")
      .range((pages.ledger - 1) * 50, pages.ledger * 50 - 1),
    db
      .from("reader_entitlements")
      .select("id,entitlement_type,source,is_active,starts_at,expires_at,work_id,works(title)", {
        count: "exact",
      })
      .eq("user_id", id)
      .order("created_at", { ascending: false })
      .order("id")
      .range((pages.entitlements - 1) * 50, pages.entitlements * 50 - 1),
    db
      .from("orders")
      .select(
        "id,provider,status,payment_status,currency,total_amount_cents,paid_at,fulfilled_at,created_at,metadata,provider_payment_id",
        { count: "exact" },
      )
      .eq("user_id", id)
      .order("created_at", { ascending: false })
      .order("id")
      .range((pages.orders - 1) * 50, pages.orders * 50 - 1),
    listManualQrAdminOrders({ userId: id, status: "all", pageSize: 50, page: pages.orders }),
    db
      .from("artales_inbox_messages")
      .select("id,subject_cs,subject_en,body_cs,body_en,created_at,category", { count: "exact" })
      .eq("user_id", id)
      .lte("available_at", new Date().toISOString())
      .order("created_at", { ascending: false })
      .order("id")
      .range((pages.messages - 1) * 50, pages.messages * 50 - 1),
    db
      .from("artales_customer_cases")
      .select(caseColumns, { count: "exact" })
      .eq("user_id", id)
      .order("updated_at", { ascending: false })
      .order("id")
      .range((pages.cases - 1) * 50, pages.cases * 50 - 1),
  ]);
  const messageIds = messages.data?.map((m) => m.id) ?? [];
  const receipts = messageIds.length
    ? await db
        .from("artales_inbox_read_receipts")
        .select("message_id,read_at")
        .eq("user_id", id)
        .in("message_id", messageIds)
    : { data: [], error: null };
  return { asOf: Date.now(), profile, wallet, ledger, entitlements, orders, qr, messages, cases, receipts };
}

export async function listCases(status: string, page: number, lookup?: string) {
  await requireAdmin();
  let query = createAdminClient()
    .from("artales_customer_cases")
    .select(
      "id,user_id,order_id,category,description,status,revision,created_at,updated_at,created_by,profiles!artales_customer_cases_user_id_fkey(display_name,email)",
      { count: "exact" },
    );
  if (status === "unresolved") query = query.neq("status", "closed");
  else if (Object.hasOwn(caseStates, status)) query = query.eq("status", status);
  if (lookup) {
    if (!isInboxId(lookup)) throw new Error("Invalid case ID");
    query = query.eq("id", lookup);
  }
  return query
    .order("updated_at", { ascending: false })
    .order("id")
    .range((page - 1) * pageSize, page * pageSize - 1);
}

export async function readCase(userId: string, caseId: string, eventPage = 1) {
  const profile = await readCustomer(userId);
  if (!profile || !isInboxId(caseId)) return null;
  const db = createAdminClient();
  const result = await db
    .from("artales_customer_cases")
    .select(caseColumns)
    .eq("id", caseId)
    .eq("user_id", userId)
    .maybeSingle();
  if (result.error) throw new Error("Případ není dostupný.");
  if (!result.data) return null;
  const [events, qr] = await Promise.all([
    db
      .from("artales_customer_case_events")
      .select(
        "id,kind,note,external_ref,sender_alias,subject,message_id,new_status,actor_id,created_at,amount_minor,currency,occurred_on",
        { count: "exact" },
      )
      .eq("case_id", caseId)
      .eq("user_id", userId)
      .order("created_at", { ascending: false })
      .order("id")
      .range((eventPage - 1) * 100, eventPage * 100 - 1),
    result.data.order_id
      ? listManualQrAdminOrders({ orderId: result.data.order_id, userId, status: "all" })
      : null,
  ]);
  const ids = events.data?.flatMap((e) => (e.message_id ? [e.message_id] : [])) ?? [];
  const receipts = ids.length
    ? await db
        .from("artales_inbox_read_receipts")
        .select("message_id,read_at")
        .eq("user_id", userId)
        .in("message_id", ids)
    : { data: [], error: null };
  const readAt = receipts.error ? null : new Map(receipts.data.map((r) => [r.message_id, r.read_at]));
  return { profile, item: result.data, events, qr, readAt };
}
