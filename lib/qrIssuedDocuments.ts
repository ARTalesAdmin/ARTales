import { createHash } from "node:crypto";
import { isQrOrderId } from "./manualQrEconomicContract";

export type QrDocumentKind = "contract_confirmation" | "payment_receipt";
export type QrDocumentIndex = Record<string, QrDocumentKind[]>;
export function isQrDocumentKind(value: unknown): value is QrDocumentKind {
  return value === "contract_confirmation" || value === "payment_receipt";
}
export function parseQrDocumentIndex(raw: unknown): QrDocumentIndex | null {
  if (!Array.isArray(raw)) return null;
  const result: QrDocumentIndex = Object.create(null);
  for (const row of raw) {
    if (!row || typeof row !== "object" || !isQrOrderId(row.order_id) || !isQrDocumentKind(row.kind)) return null;
    const kinds = result[row.order_id] ??= [];
    if (kinds.includes(row.kind)) return null;
    kinds.push(row.kind);
  }
  return result;
}
export function parseQrIssuedDocument(raw: unknown, orderId: string, kind: QrDocumentKind): string | null {
  if (!isQrOrderId(orderId) || !isQrDocumentKind(kind) || !raw || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;
  if (r.order_id !== orderId || r.kind !== kind || r.format_version !== "artales-qr-document-v1" ||
      (r.locale !== "cs" && r.locale !== "en") || typeof r.content !== "string" ||
      r.content.length < 1 || r.content.length > 1040000 || typeof r.sha256 !== "string" ||
      createHash("sha256").update(r.content,"utf8").digest("hex") !== r.sha256) return null;
  return r.content;
}
