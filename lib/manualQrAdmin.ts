import "server-only";
import { isQrOrderId, parseQrPaymentEvidence, parseQrFulfillmentResult, parseQrPendingResult, isCorrectionReason, parseQrCorrectionResult, parseCorrectionCase, type CorrectionCase } from "@/lib/manualQrEconomicContract";
import { createAdminClient } from "@/lib/supabase/admin";
import { formatManualPaymentAmount } from "@/lib/manualQrPayments";

export type ManualQrAdminOrder = {
  id: string;
  userId: string | null;
  userEmail: string | null;
  userName: string | null;
  userHandle: string | null;
  createdAt: string;
  status: string;
  paymentStatus: string;
  totalAmountCents: number;
  currency: string;
  formattedAmount: string;
  variableSymbol: string | null;
  paymentMessage: string | null;
  checkoutKind: string;
  billingCountry: string | null;
  paymentRail: string | null;
  creditAmount: number | null;
  itemId: string | null;
  itemTitle: string | null;
  itemType: string | null;
  fulfillmentStatus: string | null;
  userReportedPaidAt: string | null;
  userCancelledAt: string | null;
  manualCancelledAt: string | null;
  creditReversedAt: string | null;
  correction: CorrectionCase | null;
};

type OrderMetadata = {
  checkout_kind?: string;
  manual_qr_reference?: string;
  manual_qr_message?: string;
  billing_country?: string;
  payment_rail?: string;
  credit_amount?: number;
  manual_paid_at?: string;
  manual_paid_by_user_id?: string;
  manual_fulfilled_at?: string;
  manual_fulfilled_by_user_id?: string;
  user_reported_paid_at?: string;
  user_cancelled_at?: string;
  manual_cancelled_at?: string;
  manual_cancelled_by_user_id?: string;
  manual_cancellation_note?: string | null;
  manual_credit_reversed_at?: string;
  economic_correction_case_id?: string;
};

type ItemMetadata = {
  credit_amount?: number;
  checkout_kind?: string;
};

type OrderRow = {
  id: string;
  user_id: string | null;
  status: string | null;
  payment_status: string | null;
  total_amount_cents: number | null;
  currency: string | null;
  metadata: Record<string, unknown> | null;
  created_at: string;
};

type OrderItemRow = {
  id: string;
  order_id: string;
  title: string | null;
  product_type: string | null;
  fulfillment_status: string | null;
  metadata: Record<string, unknown> | null;
};

type ProfileRow = {
  id: string;
  email: string | null;
  display_name: string | null;
  handle: string | null;
};

function asMetadata(value: Record<string, unknown> | null | undefined) {
  return (value ?? {}) as OrderMetadata & ItemMetadata;
}

export type ManualQrAdminOrderList = {
  orders: ManualQrAdminOrder[];
  total: number;
  page: number;
  pageSize: number;
  available: boolean;
};

export async function listManualQrAdminOrders(options: {
  page?: number;
  pageSize?: number;
  status?: "active" | "cancelled" | "all" | "reported";
  userId?: string;
  orderId?: string;
} = {}): Promise<ManualQrAdminOrderList> {
  const admin = createAdminClient();
  const pageSize = Math.min(Math.max(options.pageSize ?? 25, 1), 100);
  const page = Math.max(options.page ?? 1, 1);
  const from = (page - 1) * pageSize;
  const to = from + pageSize - 1;
  const statusFilter = options.status ?? "active";

  let query = admin
    .from("orders")
    .select("id, user_id, status, payment_status, total_amount_cents, currency, metadata, created_at", { count: "exact" })
    .eq("provider", "manual_qr");

  if (options.userId) query = query.eq("user_id", options.userId);
  if (options.orderId) query = query.eq("id", options.orderId);
  if (statusFilter === "active") {
    query = query.not("status", "in", "(cancelled,refunded)");
  } else if (statusFilter === "reported") {
    query = query.eq("status","pending_payment").eq("payment_status","pending").not("metadata->>user_reported_paid_at","is",null).neq("metadata->>user_reported_paid_at","");
  } else if (statusFilter === "cancelled") {
    query = query.in("status", ["cancelled", "refunded"]);
  }

  const ordered = statusFilter==="reported" ? query.order("metadata->>user_reported_paid_at",{ascending:true}) : query.order("created_at",{ascending:false});
  const { data: orders, error, count } = await ordered.order("id").range(from, to);

  if (error) {
    return { orders: [], total: 0, page, pageSize, available: false };
  }

  const orderRows = (orders ?? []) as OrderRow[];
  const orderIds = orderRows.map((order) => order.id);
  const userIds = Array.from(new Set(orderRows.map((order) => order.user_id).filter(Boolean))) as string[];

  const [itemsResult, profilesResult, casesResult] = await Promise.all([
    orderIds.length > 0
      ? admin
          .from("order_items")
          .select("id, order_id, title, product_type, fulfillment_status, metadata")
          .in("order_id", orderIds)
      : Promise.resolve({ data: [], error: null }),
    userIds.length > 0
      ? admin
          .from("profiles")
          .select("id, email, display_name, handle")
          .in("id", userIds)
      : Promise.resolve({ data: [], error: null }),
    orderIds.length > 0
      ? admin.from("artales_economic_correction_cases")
          .select("id,order_id,reason,outcome,review_reason,emission_id,reversal_id,reversed_at_credit,created_at")
          .in("order_id",orderIds)
      : Promise.resolve({data:[],error:null}),
  ]);

  let available=!itemsResult.error && !profilesResult.error && !casesResult.error;
  const casesByOrder=new Map<string,CorrectionCase>();
  for (const raw of casesResult.data ?? []) {
    const parsed=parseCorrectionCase(raw);
    if (!parsed || !orderIds.includes(parsed.orderId) || casesByOrder.has(parsed.orderId)) {
      available=false;
      continue;
    }
    casesByOrder.set(parsed.orderId,parsed);
  }
  for (const order of orderRows) {
    const marker=asMetadata(order.metadata).economic_correction_case_id;
    const c=casesByOrder.get(order.id);
    // Separate REST reads can race a correction; fail closed and ask to reload.
    if ((marker ?? null)!==(c?.caseId ?? null)) available=false;
  }

  const itemByOrderId = new Map<string, OrderItemRow>();
  for (const item of ((itemsResult.data ?? []) as OrderItemRow[])) {
    if (!itemByOrderId.has(item.order_id)) itemByOrderId.set(item.order_id, item);
  }

  const profileById = new Map<string, ProfileRow>();
  for (const profile of ((profilesResult.data ?? []) as ProfileRow[])) {
    profileById.set(profile.id, profile);
  }

  const mappedOrders = orderRows.map((order) => {
    const orderMetadata = asMetadata(order.metadata);
    const item = itemByOrderId.get(order.id) ?? null;
    const itemMetadata = asMetadata(item?.metadata);
    const profile = order.user_id ? profileById.get(order.user_id) ?? null : null;
    const totalAmountCents = Number(order.total_amount_cents ?? 0);
    const currency = String(order.currency ?? "EUR");
    const checkoutKind = String(orderMetadata.checkout_kind ?? item?.product_type ?? "manual_qr");
    const creditAmount = Number(orderMetadata.credit_amount ?? itemMetadata.credit_amount ?? 0) || null;

    return {
      id: order.id,
      userId: order.user_id,
      userEmail: profile?.email ?? null,
      userName: profile?.display_name ?? null,
      userHandle: profile?.handle ?? null,
      createdAt: order.created_at,
      status: String(order.status ?? "pending_payment"),
      paymentStatus: String(order.payment_status ?? "pending"),
      totalAmountCents,
      currency,
      formattedAmount: formatManualPaymentAmount(totalAmountCents, currency),
      variableSymbol: orderMetadata.manual_qr_reference ?? null,
      paymentMessage: orderMetadata.manual_qr_message ?? null,
      checkoutKind,
      billingCountry: orderMetadata.billing_country ?? null,
      paymentRail: orderMetadata.payment_rail ?? null,
      creditAmount,
      itemId: item?.id ?? null,
      itemTitle: item?.title ?? null,
      itemType: item?.product_type ?? null,
      fulfillmentStatus: item?.fulfillment_status ?? null,
      userReportedPaidAt: orderMetadata.user_reported_paid_at ?? null,
      userCancelledAt: orderMetadata.user_cancelled_at ?? null,
      manualCancelledAt: orderMetadata.manual_cancelled_at ?? null,
      creditReversedAt: orderMetadata.manual_credit_reversed_at ?? null,
      correction: casesByOrder.get(order.id) ?? null,
    };
  });

  return { orders: mappedOrders, total: count ?? mappedOrders.length, page, pageSize, available };
}

// Called only by server actions after requireAdmin. SQL checks the same actor
// again, and the only write path is the canonical RPC.
export async function fulfillManualQrOrder(params: {
  orderId: string;
  adminUserId: string;
  evidence: Parameters<typeof parseQrPaymentEvidence>[0];
}) {
  if (!isQrOrderId(params.orderId)) return {ok:false as const,reason:"order_not_found"};
  const evidence=parseQrPaymentEvidence(params.evidence);
  if (!evidence || evidence.reference.toLowerCase()===params.orderId.toLowerCase()) {
    return {ok:false as const,reason:"invalid_payment_evidence"};
  }
  try {
    const client=createAdminClient();
    // Reject obvious misuse of the order's own variable symbol as bank evidence.
    // The operator must independently verify a real bank transaction.
    const {data:order,error:loadError}=await client.from("orders").select("metadata").eq("id",params.orderId).eq("provider","manual_qr").maybeSingle();
    if (loadError) return {ok:false as const,reason:"unknown_result"};
    if (!order) return {ok:false as const,reason:"order_not_found"};
    if (evidence.reference===order.metadata?.manual_qr_reference) return {ok:false as const,reason:"invalid_payment_evidence"};
    const {data,error}=await client.rpc("artales_fulfill_verified_payment",{
      p_order_id:params.orderId,p_provider:"manual_qr",p_payment_id:evidence.paymentId,
      p_amount_cents:evidence.amountMinor,p_currency:evidence.currency,p_actor_id:params.adminUserId,
    });
    if (error) return {ok:false as const,reason:"unknown_result"};
    return parseQrFulfillmentResult(data,params.orderId);
  } catch {
    return {ok:false as const,reason:"unknown_result"};
  }
}

// Settled orders cannot use this endpoint. C1b implements a separate audited
// economic correction; never claim a refund or write a negative ledger here.
export async function cancelManualQrOrderAsAdmin(params:{orderId:string;adminUserId:string}) {
  if (!isQrOrderId(params.orderId)) return {ok:false as const,reason:"order_not_found"};
  try {
    const {data,error}=await createAdminClient().rpc("artales_manual_qr_pending_action",{
      p_order_id:params.orderId,p_actor_id:params.adminUserId,p_action:"admin_cancel_pending",
    });
    if (error) return {ok:false as const,reason:"unknown_result"};
    return parseQrPendingResult(data,"admin_cancel_pending");
  } catch {
    return {ok:false as const,reason:"unknown_result"};
  }
}

// Admin server action supplies the authenticated actor; C1b checks it again.
export async function openManualQrCorrection(params:{orderId:string;adminUserId:string;reason:unknown}) {
  if (!isQrOrderId(params.orderId)) return {ok:false as const,reason:"order_not_found"};
  if (!isCorrectionReason(params.reason)) return {ok:false as const,reason:"invalid_correction_reason"};
  try {
    const client=createAdminClient();
    const {data:order,error:loadError}=await client.from("orders").select("id").eq("id",params.orderId).eq("provider","manual_qr").maybeSingle();
    if (loadError) return {ok:false as const,reason:"unknown_result"};
    if (!order) return {ok:false as const,reason:"order_not_found"};
    const {data,error}=await client.rpc("artales_open_economic_correction",{
      p_order_id:params.orderId,p_actor_id:params.adminUserId,p_reason:params.reason,
    });
    if (error) return {ok:false as const,reason:"unknown_result"};
    return parseQrCorrectionResult(data,params.orderId);
  } catch {
    return {ok:false as const,reason:"unknown_result"};
  }
}


// An operational signal, not bank evidence. Only called for an authorized admin.
export async function countReportedPendingQrPayments(): Promise<number | null> {
  try {
    const {count,error}=await createAdminClient().from("orders").select("id",{count:"exact",head:true})
      .eq("provider","manual_qr").eq("status","pending_payment").eq("payment_status","pending")
      .not("metadata->>user_reported_paid_at","is",null).neq("metadata->>user_reported_paid_at","");
    return error ? null : count ?? null;
  } catch {return null;}
}
