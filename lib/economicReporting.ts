// Versioned read-only reporting contract. Pure helpers shared by UI, CSV and tests.
export type EconomicPeriod = { year: number; month: number | null };
type MoneyRow = {
  evidence: "recorded_confirmation" | "legacy_assertion";
  provider: string;
  currency: string;
  billing_country: string;
  kind: string;
  orders: string;
  amount_minor: string;
};
type AtRow = { source: string; entries: string; positive_at: string; negative_at: string };
export const qualityKeys = [
  "legacy_payment_assertions_all_time", "legacy_missing_payment_date_all_time",
  "legacy_invalid_amount_all_time", "legacy_invalid_currency_all_time", "pending_qr_all_time",
  "refund_markers_all_time", "negative_wallets_at_cutoff",
  "unclassified_seller_or_environment_all_time",
] as const;
export const unavailableKeys = ["bank_reconciled_receipts", "bank_reconciled_refunds", "costs", "fees", "payouts", "tax_due", "net_cash"] as const;
export type EconomicReport = {
  version: 1;
  year: number;
  month: number | null;
  period_start: string;
  period_end_exclusive: string;
  cutoff_exclusive: string;
  timezone: "Europe/Prague";
  money_basis: "confirmation_recorded_at_not_bank_settlement";
  money: MoneyRow[];
  refund_basis: "manual_attestation_occurred_on_not_bank_reconciliation";
  refunds: { currency: string; events: string; amount_minor: string }[];
  corrections: { reason: string; outcome: string; cases: string; reversed_at: string }[];
  wallet: { opening_at: string; closing_at: string; positive_at: string; negative_at: string; scope: "all_at_ledger_including_legacy" };
  at_by_source: AtRow[];
  quality: Record<(typeof qualityKeys)[number], string>;
  financial_values_unavailable: Record<(typeof unavailableKeys)[number], null>;
};

export function parseEconomicPeriod(year: unknown, month: unknown, now = new Date()): EconomicPeriod | null {
  if (year === undefined && month === undefined) {
    const parts = new Intl.DateTimeFormat("en-US", { timeZone: "Europe/Prague", year: "numeric", month: "numeric" }).formatToParts(now);
    return { year: Number(parts.find(p => p.type === "year")?.value), month: Number(parts.find(p => p.type === "month")?.value) };
  }
  if (typeof year !== "string" || !/^\d{4}$/.test(year) || Number(year) < 2000 || Number(year) > 2100) return null;
  if (month === undefined || month === "all") return { year: Number(year), month: null };
  if (typeof month !== "string" || !/^(?:[1-9]|1[0-2])$/.test(month)) return null;
  return { year: Number(year), month: Number(month) };
}

function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("invalid_report");
  return value as Record<string, unknown>;
}
function label(value: unknown): string {
  if (typeof value !== "string" || !value.trim() || value.length > 200 || /[\u0000-\u001f\u007f]/.test(value)) throw new Error("invalid_report");
  return value;
}
function integer(value: unknown, signed = false): string {
  if (typeof value !== "string" || !(signed ? /^-?(?:0|[1-9]\d*)$/ : /^(?:0|[1-9]\d*)$/).test(value) || value.length > 80) throw new Error("invalid_report");
  return value;
}
function date(value: unknown): string {
  const result = label(value);
  if (!/^\d{4}-\d{2}-\d{2}T/.test(result) || !/(?:Z|[+-]\d{2}:\d{2})$/.test(result) || !Number.isFinite(Date.parse(result))) throw new Error("invalid_report");
  return result;
}
function array<T>(value: unknown, parse: (value: unknown) => T): T[] {
  if (!Array.isArray(value)) throw new Error("invalid_report");
  return value.map(parse);
}
export function parseEconomicReport(raw: unknown, period: EconomicPeriod): EconomicReport {
  const r = object(raw);
  if (r.ok !== true || r.version !== 1 || r.year !== period.year || r.month !== period.month ||
      r.timezone !== "Europe/Prague" || r.money_basis !== "confirmation_recorded_at_not_bank_settlement" || r.refund_basis !== "manual_attestation_occurred_on_not_bank_reconciliation") throw new Error("invalid_report");
  const period_start = date(r.period_start), period_end_exclusive = date(r.period_end_exclusive), cutoff_exclusive = date(r.cutoff_exclusive);
  if (Date.parse(period_start) >= Date.parse(period_end_exclusive) || Date.parse(cutoff_exclusive) < Date.parse(period_start) ||
      Date.parse(cutoff_exclusive) > Date.parse(period_end_exclusive)) throw new Error("invalid_report");
  const w = object(r.wallet), q = object(r.quality), unavailable = object(r.financial_values_unavailable);
  if (w.scope !== "all_at_ledger_including_legacy" || q.scope !== "all_orders_current_state_unless_noted") throw new Error("invalid_report");
  const quality = Object.fromEntries(qualityKeys.map(k => [k, integer(q[k])])) as EconomicReport["quality"];
  if (unavailableKeys.some(k => unavailable[k] !== null)) throw new Error("invalid_report");
  const wallet = {
    opening_at: integer(w.opening_at, true), closing_at: integer(w.closing_at, true),
    positive_at: integer(w.positive_at), negative_at: integer(w.negative_at),
    scope: "all_at_ledger_including_legacy" as const,
  };
  if (BigInt(wallet.opening_at) + BigInt(wallet.positive_at) - BigInt(wallet.negative_at) !== BigInt(wallet.closing_at)) throw new Error("invalid_report");
  const at_by_source = array(r.at_by_source, v => {
    const row = object(v);
    return { source: label(row.source), entries: integer(row.entries), positive_at: integer(row.positive_at), negative_at: integer(row.negative_at) };
  });
  const sum = (key: "positive_at" | "negative_at") => at_by_source.reduce((n, row) => n + BigInt(row[key]), BigInt(0));
  if (sum("positive_at") !== BigInt(wallet.positive_at) || sum("negative_at") !== BigInt(wallet.negative_at)) throw new Error("invalid_report");
  const money = array(r.money, (v): MoneyRow => {
    const row = object(v);
    if (row.evidence !== "recorded_confirmation" && row.evidence !== "legacy_assertion") throw new Error("invalid_report");
    // Invalid legacy currencies are excluded from monetary sums and counted separately.
    const currency = label(row.currency);
    if (!/^[A-Z]{3}$/.test(currency) || (row.evidence === "recorded_confirmation" && !["CZK","EUR"].includes(currency))) throw new Error("invalid_report");
    return { evidence: row.evidence, currency, provider: label(row.provider), billing_country: label(row.billing_country),
      kind: label(row.kind), orders: integer(row.orders), amount_minor: integer(row.amount_minor) };
  });
  const refunds = array(r.refunds, v => {
    const row = object(v);
    if (row.currency !== "CZK" && row.currency !== "EUR") throw new Error("invalid_report");
    return { currency: row.currency, events: integer(row.events), amount_minor: integer(row.amount_minor) };
  });
  const corrections = array(r.corrections, v => {
    const row = object(v);
    if (!["fraud","customer_withdrawal","payment_failure","admin_error"].includes(String(row.reason)) ||
        !["review_required","internal_corrected"].includes(String(row.outcome))) throw new Error("invalid_report");
    const reversed_at = integer(row.reversed_at);
    if ((row.outcome === "review_required") !== (reversed_at === "0")) throw new Error("invalid_report");
    return { reason: label(row.reason), outcome: label(row.outcome), cases: integer(row.cases), reversed_at };
  });
  return { version: 1, year: period.year, month: period.month, period_start, period_end_exclusive, cutoff_exclusive,
    timezone: "Europe/Prague", money_basis: "confirmation_recorded_at_not_bank_settlement", money, wallet, at_by_source, quality,
    refund_basis: "manual_attestation_occurred_on_not_bank_reconciliation", refunds, corrections,
    financial_values_unavailable: Object.fromEntries(unavailableKeys.map(k => [k, null])) as EconomicReport["financial_values_unavailable"] };
}

export function totalsByCurrency(report: EconomicReport) {
  const groups = new Map<string, { evidence: MoneyRow["evidence"]; currency: string; amount: bigint; orders: bigint }>();
  for (const row of report.money) {
    const key = JSON.stringify([row.evidence, row.currency]);
    const g = groups.get(key) ?? { evidence: row.evidence, currency: row.currency, amount: BigInt(0), orders: BigInt(0) };
    g.amount += BigInt(row.amount_minor);
    g.orders += BigInt(row.orders);
    groups.set(key, g);
  }
  return [...groups.values()].sort((a,b) => a.evidence.localeCompare(b.evidence) || a.currency.localeCompare(b.currency))
    .map(g => ({ evidence: g.evidence, currency: g.currency, amount_minor: String(g.amount), orders: String(g.orders) }));
}
export function formatReportMoney(minor: string, currency: string, locale: "cs" | "en" = "cs"): string {
  if (currency !== "CZK" && currency !== "EUR") return minor + " " + currency + (locale === "cs" ? " (nejmenší jednotky)" : " (minor units)");
  const digits = integer(minor).padStart(3, "0");
  return digits.slice(0, -2).replace(/\B(?=(\d{3})+(?!\d))/g, "\u00a0") + (locale === "cs" ? "," : ".") + digits.slice(-2) + " " + currency;
}
export function economicPeriodQuery(period: EconomicPeriod): string {
  return new URLSearchParams({ year: String(period.year), month: period.month === null ? "all" : String(period.month) }).toString();
}

// Quoted UTF-8 semicolon CSV. Spreadsheet formula protection applies to text,
// not to validated integer data. Unknown values stay blank, not zero.
function cell(value: string, numeric = false): string {
  const safe = numeric ? integer(value, true) : /^[\s\u0000-\u001f\u007f]*[=+\-@]/.test(value) ? "'" + value : value;
  return '"' + safe.replace(/"/g, '""') + '"';
}
export function economicReportCsv(r: EconomicReport): string {
  const rows: string[] = [];
  const append = (section: string, metric: string, evidence = "", currency = "", provider = "", country = "", kind = "", value = "", count = "", numeric = false) => {
    rows.push([cell(section), cell(metric), cell(evidence), cell(currency), cell(provider), cell(country), cell(kind),
      cell(value, numeric && value !== ""), cell(count, count !== "")].join(";"));
  };
  rows.push(["section", "metric", "evidence", "currency", "provider", "billing_country", "kind", "value", "count"].map(v => cell(v)).join(";"));
  append("report", "version", "", "", "", "", "", String(r.version), "", true);
  append("report", "period_start", "", "", "", "", "", r.period_start);
  append("report", "period_end_exclusive", "", "", "", "", "", r.period_end_exclusive);
  append("report", "cutoff_exclusive", "", "", "", "", "", r.cutoff_exclusive);
  append("report", "timezone", "", "", "", "", "", r.timezone);
  append("report", "money_basis", "", "", "", "", "", r.money_basis);
  append("report", "refund_basis", "", "", "", "", "", r.refund_basis);
  append("report", "wallet_scope", "", "", "", "", "", r.wallet.scope);
  append("report", "warning", "", "", "", "", "", "Not tax return or reconciled bank cash; seller/test-live unclassified");
  for (const row of r.money) append("money", "amount_minor", row.evidence, row.currency, row.provider, row.billing_country, row.kind, row.amount_minor, row.orders, true);
  for (const row of totalsByCurrency(r)) append("money_total", "amount_minor", row.evidence, row.currency, "", "", "", row.amount_minor, row.orders, true);
  for (const row of r.refunds) append("refund", "amount_minor", "manual_attestation", row.currency, "", "", "", row.amount_minor, row.events, true);
  for (const row of r.corrections) append("correction", "reversed_at", row.outcome, "", "", "", row.reason, row.reversed_at, row.cases, true);
  for (const key of ["opening_at", "positive_at", "negative_at", "closing_at"] as const) append("wallet", key, "", "", "", "", "", r.wallet[key], "", true);
  for (const row of r.at_by_source) {
    append("at_source", "positive_at", "", "", "", "", row.source, row.positive_at, row.entries, true);
    append("at_source", "negative_at", "", "", "", "", row.source, row.negative_at, row.entries, true);
  }
  for (const key of qualityKeys) append("quality", key, "", "", "", "", "", r.quality[key], "", true);
  for (const key of unavailableKeys) append("unavailable", key);
  return "\uFEFF" + rows.join("\r\n") + "\r\n";
}
