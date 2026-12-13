import "server-only";
import { isQrOrderId, normalizeQrRequestKey, parseQrCheckoutResult, parseQrPendingResult } from "@/lib/manualQrEconomicContract";
import { createAdminClient } from "@/lib/supabase/admin";
import { getCurrentProfile } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import type { SupportedLocale } from "@/lib/i18n/config";

export type ManualQrCheckoutKind = "credit_topup" | "support";

export type ManualQrCountry = {
  code: string;
  label: string;
  labelCs?: string;
  labelEn?: string;
};

export type ManualQrPackage = {
  code: string;
  title: string;
  description: string;
  amountCents: number;
  creditAmount?: number;
  badge?: string;
};

export type ManualQrPaymentConfig = {
  accountName: string;
  bankName: string;
  accountNumber: string;
  iban: string;
  bic: string;
  note: string;
  isConfigured: boolean;
};

export type ManualQrOrderSummary = {
  id: string;
  status: string;
  paymentStatus: string;
  totalAmountCents: number;
  currency: string;
  variableSymbol: string;
  paymentMessage: string;
  createdAt: string;
  kind: ManualQrCheckoutKind;
  billingCountry: string | null;
  paymentRail: string | null;
  qrPayload: string | null;
  qrImageUrl: string;
  userReportedPaidAt: string | null;
  userCancelledAt: string | null;
  manualCancelledAt: string | null;
  item: {
    title: string;
    productType: string;
    fulfillmentStatus: string;
  } | null;
};

type OrderMetadata = {
  idempotency_key?: string;
  manual_qr_reference?: string;
  manual_qr_message?: string;
  manual_qr_kind?: ManualQrCheckoutKind;
  checkout_kind?: ManualQrCheckoutKind;
  billing_country?: string;
  payment_rail?: string;
  credit_amount?: number;
  user_reported_paid_at?: string;
  user_cancelled_at?: string;
  manual_cancelled_at?: string;
};

type OrderRow = {
  id: string;
  status: string | null;
  payment_status: string | null;
  total_amount_cents: number | null;
  currency: string | null;
  metadata: Record<string, unknown> | null;
  created_at: string;
};

type OrderItemRow = {
  title: string | null;
  product_type: string | null;
  fulfillment_status: string | null;
};

// Commercial activation is separate from the C1 release; keep new purchases closed until C3.
export const MANUAL_QR_PURCHASES_OPEN: boolean = false;
export const MANUAL_QR_CURRENCY = "EUR";
export const MANUAL_QR_CZ_CURRENCY = "CZK";
export const DEFAULT_CZK_CENTS_PER_EUR = 2500;

export const MANUAL_QR_COUNTRIES: ManualQrCountry[] = [
  { code: "AT", label: "Rakousko", labelCs: "Rakousko", labelEn: "Austria" },
  { code: "BE", label: "Belgie", labelCs: "Belgie", labelEn: "Belgium" },
  { code: "BG", label: "Bulharsko", labelCs: "Bulharsko", labelEn: "Bulgaria" },
  { code: "HR", label: "Chorvatsko", labelCs: "Chorvatsko", labelEn: "Croatia" },
  { code: "CY", label: "Kypr", labelCs: "Kypr", labelEn: "Cyprus" },
  { code: "CZ", label: "Česko", labelCs: "Česko", labelEn: "Czechia" },
  { code: "DK", label: "Dánsko", labelCs: "Dánsko", labelEn: "Denmark" },
  { code: "EE", label: "Estonsko", labelCs: "Estonsko", labelEn: "Estonia" },
  { code: "FI", label: "Finsko", labelCs: "Finsko", labelEn: "Finland" },
  { code: "FR", label: "Francie", labelCs: "Francie", labelEn: "France" },
  { code: "DE", label: "Německo", labelCs: "Německo", labelEn: "Germany" },
  { code: "GR", label: "Řecko", labelCs: "Řecko", labelEn: "Greece" },
  { code: "HU", label: "Maďarsko", labelCs: "Maďarsko", labelEn: "Hungary" },
  { code: "IE", label: "Irsko", labelCs: "Irsko", labelEn: "Ireland" },
  { code: "IT", label: "Itálie", labelCs: "Itálie", labelEn: "Italy" },
  { code: "LV", label: "Lotyšsko", labelCs: "Lotyšsko", labelEn: "Latvia" },
  { code: "LT", label: "Litva", labelCs: "Litva", labelEn: "Lithuania" },
  { code: "LU", label: "Lucembursko", labelCs: "Lucembursko", labelEn: "Luxembourg" },
  { code: "MT", label: "Malta", labelCs: "Malta", labelEn: "Malta" },
  { code: "NL", label: "Nizozemsko", labelCs: "Nizozemsko", labelEn: "Netherlands" },
  { code: "PL", label: "Polsko", labelCs: "Polsko", labelEn: "Poland" },
  { code: "PT", label: "Portugalsko", labelCs: "Portugalsko", labelEn: "Portugal" },
  { code: "RO", label: "Rumunsko", labelCs: "Rumunsko", labelEn: "Romania" },
  { code: "SK", label: "Slovensko", labelCs: "Slovensko", labelEn: "Slovakia" },
  { code: "SI", label: "Slovinsko", labelCs: "Slovinsko", labelEn: "Slovenia" },
  { code: "ES", label: "Španělsko", labelCs: "Španělsko", labelEn: "Spain" },
  { code: "SE", label: "Švédsko", labelCs: "Švédsko", labelEn: "Sweden" },
];

const MANUAL_QR_COUNTRY_CODES = new Set(MANUAL_QR_COUNTRIES.map((country) => country.code));

export function getManualQrCountries(locale: SupportedLocale = "cs"): ManualQrCountry[] {
  return MANUAL_QR_COUNTRIES.map((country) => ({
    ...country,
    label: locale === "en" ? country.labelEn ?? country.label : country.labelCs ?? country.label,
  }));
}

function getCzkCentsPerEur() {
  const raw = Number.parseInt(process.env.ARTALES_QR_CZK_CENTS_PER_EUR ?? "", 10);
  return Number.isFinite(raw) && raw > 0 ? raw : DEFAULT_CZK_CENTS_PER_EUR;
}

function resolveManualQrAmount(packageItem: ManualQrPackage, billingCountry: string) {
  if (billingCountry === "CZ") {
    return {
      amountCents: Math.round((packageItem.amountCents / 100) * getCzkCentsPerEur()),
      currency: MANUAL_QR_CZ_CURRENCY,
      paymentRail: "cz_domestic_qr",
    };
  }

  return {
    amountCents: packageItem.amountCents,
    currency: MANUAL_QR_CURRENCY,
    paymentRail: "sepa_qr",
  };
}

export const CREDIT_TOPUP_PACKAGES: ManualQrPackage[] = [
  {
    code: "credit_5",
    title: "Startovací kredit",
    description: "Dobré pro první odemčení a vyzkoušení placené vrstvy ARTales.",
    amountCents: 500,
    creditAmount: 5,
  },
  {
    code: "credit_10",
    title: "Čtenářský kredit",
    description: "Praktický balíček pro několik online odemčení nebo první PDF/EPUB nabídky.",
    amountCents: 1000,
    creditAmount: 10,
    badge: "Doporučeno pro start",
  },
  {
    code: "credit_20",
    title: "Rozšířený kredit",
    description: "Pohodlnější rezerva pro častější čtení, edice a budoucí členské výhody.",
    amountCents: 2000,
    creditAmount: 20,
  },
  {
    code: "credit_50",
    title: "Patronní kredit",
    description: "Vyšší kredit pro podporovatele, školy, testování větší knihovny nebo budoucí služby.",
    amountCents: 5000,
    creditAmount: 50,
  },
];

export const SUPPORT_PACKAGES: ManualQrPackage[] = [
  {
    code: "support_5",
    title: "Malá podpora",
    description: "Pomůže s provozem, přípravou edic a dalším vývojem platformy.",
    amountCents: 500,
  },
  {
    code: "support_10",
    title: "Podpora ARTales",
    description: "Dobrá jednorázová podpora nezávislého literárního prostoru.",
    amountCents: 1000,
    badge: "Dobrý start",
  },
  {
    code: "support_25",
    title: "Mecenášský příspěvek",
    description: "Pomáhá posouvat knihovnu, vizuály, ediční práci a nové funkce.",
    amountCents: 2500,
  },
  {
    code: "support_50",
    title: "Patron ARTales",
    description: "Výraznější podpora pro vznik dlouhodobé literární a ediční platformy.",
    amountCents: 5000,
  },
];

function shortOrderCode(orderId: string) {
  return orderId.replace(/-/g, "").slice(0, 10).toUpperCase();
}

function normalizeCountry(value: string) {
  const country = value.trim().toUpperCase();
  return MANUAL_QR_COUNTRY_CODES.has(country) ? country : null;
}

function getPackage(kind: ManualQrCheckoutKind, packageCode: string) {
  const packages = kind === "credit_topup" ? CREDIT_TOPUP_PACKAGES : SUPPORT_PACKAGES;
  return packages.find((item) => item.code === packageCode) ?? null;
}

function normalizePackageCode(value: string) {
  return value.trim().toLowerCase();
}

function normalizeCheckoutKind(value: string): ManualQrCheckoutKind | null {
  if (value === "credit_topup" || value === "support") return value;
  return null;
}

function formatAmountForQr(amountCents: number) {
  return (amountCents / 100).toFixed(2);
}

function sanitizeSpdValue(value: string) {
  return value
    .replace(/\*/g, " ")
    .replace(/[\r\n]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 60);
}

export function getManualQrPaymentConfig(locale: SupportedLocale = "cs"): ManualQrPaymentConfig {
  const accountName = process.env.ARTALES_QR_ACCOUNT_NAME ?? "ARTales";
  const bankName = process.env.ARTALES_QR_BANK_NAME ?? "";
  const accountNumber = process.env.ARTALES_QR_ACCOUNT_NUMBER ?? "";
  const iban = (process.env.ARTALES_QR_IBAN ?? "").replace(/\s+/g, "").toUpperCase();
  const bic = (process.env.ARTALES_QR_BIC ?? "").replace(/\s+/g, "").toUpperCase();
  const localizedDefaultNote = locale === "en"
    ? "Credit or support is activated manually after payment is matched."
    : "Kredit nebo podpora se aktivuje ručně po spárování platby.";
  const legacyNote = process.env.ARTALES_QR_PAYMENT_NOTE;
  const localizedNote = locale === "en"
    ? process.env.ARTALES_QR_PAYMENT_NOTE_EN
    : process.env.ARTALES_QR_PAYMENT_NOTE_CS;
  const note = localizedNote ?? legacyNote ?? localizedDefaultNote;

  return {
    accountName,
    bankName,
    accountNumber,
    iban,
    bic,
    note,
    isConfigured: Boolean(iban),
  };
}

export function formatManualPaymentAmount(amountCents: number, currency: string) {
  const amount = amountCents / 100;
  const normalizedCurrency = currency.toUpperCase();

  if (normalizedCurrency === "EUR") {
    return `€${amount.toFixed(2)}`;
  }

  if (normalizedCurrency === "CZK") {
    return `${new Intl.NumberFormat("cs-CZ", { maximumFractionDigits: amountCents % 100 === 0 ? 0 : 2 }).format(amount)} Kč`;
  }

  return `${amount.toFixed(2)} ${normalizedCurrency}`;
}

export function createManualQrPaymentMessage(orderId: string, kind: ManualQrCheckoutKind) {
  const prefix = kind === "credit_topup" ? "ARTales kredit" : "ARTales podpora";
  return `${prefix} ${shortOrderCode(orderId)}`;
}

export function createQrPaymentPayload(params: {
  amountCents: number;
  currency: string;
  variableSymbol: string;
  message: string;
}) {
  const config = getManualQrPaymentConfig();
  if (!config.iban) return null;

  const account = config.bic ? `${config.iban}+${config.bic}` : config.iban;

  return [
    "SPD",
    "1.0",
    `ACC:${account}`,
    `AM:${formatAmountForQr(params.amountCents)}`,
    `CC:${params.currency.toUpperCase()}`,
    `X-VS:${params.variableSymbol}`,
    `MSG:${sanitizeSpdValue(params.message)}`,
  ].join("*");
}

export async function createManualQrOrder(params: {
  kind: ManualQrCheckoutKind;
  packageCode: string;
  billingCountry: string;
  submissionKey?: string | null;
}) {
  const kind=normalizeCheckoutKind(params.kind);
  const packageCode=normalizePackageCode(params.packageCode);
  const billingCountry=normalizeCountry(params.billingCountry);
  if (!kind) return {ok:false as const,reason:"invalid_kind"};
  if (!billingCountry) return {ok:false as const,reason:"unsupported_country"};
  const selectedPackage=getPackage(kind,packageCode);
  if (!selectedPackage || selectedPackage.amountCents<=0) return {ok:false as const,reason:"invalid_package"};
  const submissionKey=normalizeQrRequestKey(params.submissionKey);
  if (!submissionKey) return {ok:false as const,reason:"invalid_request_key"};
  const user=await getCurrentProfile();
  if (!user || !isActiveProfile(user)) return {ok:false as const,reason:"not_authenticated"};
  if (!MANUAL_QR_PURCHASES_OPEN) return {ok:false as const,reason:"purchases_closed"};
  const paymentAmount=resolveManualQrAmount(selectedPackage,billingCountry);
  if (!Number.isSafeInteger(paymentAmount.amountCents) || paymentAmount.amountCents<=0 || paymentAmount.amountCents>2147483647) {
    return {ok:false as const,reason:"invalid_checkout_terms"};
  }
  const title=kind==="credit_topup"
    ? `Dobití kreditu ARTales · ${selectedPackage.creditAmount} kreditů`
    : `Podpora ARTales · ${selectedPackage.title}`;
  try {
    const {data,error}=await createAdminClient().rpc("artales_create_manual_qr_order",{
      p_user_id:user.id,p_request_key:submissionKey,p_kind:kind,p_package_code:selectedPackage.code,
      p_country:billingCountry,p_rail:paymentAmount.paymentRail,p_currency:paymentAmount.currency,
      p_amount_cents:paymentAmount.amountCents,p_base_eur_cents:selectedPackage.amountCents,
      p_credit_amount:selectedPackage.creditAmount??null,p_title:title,
    });
    if (error) return {ok:false as const,reason:"unknown_result"};
    return parseQrCheckoutResult(data);
  } catch {
    return {ok:false as const,reason:"unknown_result"};
  }
}

export async function getManualQrOrderSummary(userId: string, orderId: string): Promise<ManualQrOrderSummary | null> {
  if (!isQrOrderId(orderId)) return null;
  const admin = createAdminClient();

  const { data: order, error: orderError } = await admin
    .from("orders")
    .select("id, status, payment_status, total_amount_cents, currency, metadata, created_at")
    .eq("id", orderId)
    .eq("user_id", userId)
    .eq("provider", "manual_qr")
    .maybeSingle();

  if (orderError) {
    console.error("Manual QR order summary load failed:", orderError);
    return null;
  }

  if (!order) return null;

  const { data: items, error: itemsError } = await admin
    .from("order_items")
    .select("title, product_type, fulfillment_status")
    .eq("order_id", orderId)
    .limit(2);

  if (itemsError || items?.length !== 1) return null;

  const typedOrder = order as OrderRow;
  const firstItem = items?.[0] as OrderItemRow | undefined;
  const metadata = (typedOrder.metadata ?? {}) as OrderMetadata;
  const kind = metadata.manual_qr_kind === "support" || metadata.checkout_kind === "support" ? "support" : "credit_topup";
  const variableSymbol = metadata.manual_qr_reference;
  const paymentMessage = metadata.manual_qr_message;
  const currency = typedOrder.currency;
  if (typeof variableSymbol !== "string" || !/^[0-9]{10}$/.test(variableSymbol) ||
      typeof paymentMessage !== "string" || !paymentMessage.trim() ||
      (currency !== "CZK" && currency !== "EUR") || firstItem?.product_type !== kind) return null;
  const paymentRail = metadata.payment_rail ?? (metadata.billing_country === "CZ" ? "cz_domestic_qr" : "sepa_qr");
  const amountCents = Number(typedOrder.total_amount_cents ?? 0);
  if (!Number.isSafeInteger(amountCents) || amountCents <= 0) return null;
  const payable = MANUAL_QR_PURCHASES_OPEN && typedOrder.status === "pending_payment" && typedOrder.payment_status === "pending" &&
    ["not_ready","pending","manual_required"].includes(String(firstItem?.fulfillment_status));

  return {
    id: String(typedOrder.id),
    status: String(typedOrder.status ?? "pending_payment"),
    paymentStatus: String(typedOrder.payment_status ?? "pending"),
    totalAmountCents: amountCents,
    currency,
    variableSymbol,
    paymentMessage,
    createdAt: String(typedOrder.created_at),
    kind,
    billingCountry: metadata.billing_country ?? null,
    paymentRail,
    qrPayload: payable ? createQrPaymentPayload({
      amountCents,
      currency,
      variableSymbol,
      message: paymentMessage,
    }) : null,
    qrImageUrl: `/api/payments/qr/${encodeURIComponent(String(typedOrder.id))}`,
    userReportedPaidAt: metadata.user_reported_paid_at ?? null,
    userCancelledAt: metadata.user_cancelled_at ?? null,
    manualCancelledAt: metadata.manual_cancelled_at ?? null,
    item: firstItem
      ? {
          title: firstItem.title ?? "ARTales platba",
          productType: firstItem.product_type ?? kind,
          fulfillmentStatus: firstItem.fulfillment_status ?? "not_ready",
        }
      : null,
  };
}


async function userQrPendingAction(orderId: string, action: "user_report" | "user_cancel") {
  const user=await getCurrentProfile();
  if (!user || !isActiveProfile(user)) return {ok:false as const,reason:"not_authenticated"};
  if (!isQrOrderId(orderId)) return {ok:false as const,reason:"not_found"};
  try {
    const {data,error}=await createAdminClient().rpc("artales_manual_qr_pending_action",{
      p_order_id:orderId,p_actor_id:user.id,p_action:action,
    });
    if (error) return {ok:false as const,reason:"unknown_result"};
    return parseQrPendingResult(data,action);
  } catch {
    return {ok:false as const,reason:"unknown_result"};
  }
}
export async function reportManualQrPaymentSent(orderId: string) {
  return userQrPendingAction(orderId,"user_report");
}
export async function cancelManualQrOrderForUser(orderId: string) {
  return userQrPendingAction(orderId,"user_cancel");
}
