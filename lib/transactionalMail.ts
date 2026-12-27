// C4c/D1: immutable document transport, separate from auth and marketing.
import { createHash } from "node:crypto";

export const MAIL_FROM = "ARTales <notifications@artales.net>";
export const MAIL_REPLY_TO = "info@artales.net";
export const MAIL_VERSION = "artales-document-mail-v1";
export const kinds = ["contract_confirmation", "payment_receipt", "withdrawal_acknowledgement"] as const;
export type MailKind = typeof kinds[number];
export const isMailKind = (v: unknown): v is MailKind => kinds.some(k => k === v);
export const isMailId = (v: unknown): v is string => typeof v === "string" && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(v);
export const isMailAddress = (v: unknown): v is string => typeof v === "string" && v.length <= 254 &&
  /^[^\s@<>,;]+@[^\s@<>,;]+\.[^\s@<>,;]+$/.test(v) && !/[\x00-\x1f\x7f]/.test(v);
export type MailSource = { reference: string; kind: MailKind; locale: "cs" | "en"; recipient: string;
  content: string; sha256: string; subject: string; attempt_id: string; started_at?: string };
export function subjectFor(kind: MailKind, locale: "cs" | "en", ref: string): string {
  const subjects = {
    contract_confirmation: ["Potvrzení objednávky", "Order confirmation"],
    payment_receipt: ["Doklad o ověřené platbě", "Verified payment receipt"],
    withdrawal_acknowledgement: ["Potvrzení přijetí odstoupení", "Acknowledgement of withdrawal"],
  };
  return "ARTales – " + subjects[kind][locale === "cs" ? 0 : 1] + " [" + ref + "]";
}
export function prepareMail(raw: unknown, reference: string, kind: MailKind) {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as Partial<MailSource>;
  if (!isMailId(reference) || r.reference !== reference || r.kind !== kind || !isMailKind(kind) ||
      !isMailId(r.attempt_id) || !isMailAddress(r.recipient) || (r.locale !== "cs" && r.locale !== "en") ||
      typeof r.content !== "string" || !r.content || Buffer.byteLength(r.content) > 2_100_000 ||
      createHash("sha256").update(r.content,"utf8").digest("hex") !== r.sha256 ||
      r.subject !== subjectFor(kind,r.locale,reference)) return null;
  const text = r.locale === "cs"
    ? "Dobrý den,\n\nv příloze zasíláme původní uložený doklad ARTales. Uchovejte si jej pro vlastní potřebu. V případě dotazů nám můžete odpovědět na tento e-mail.\n\nTým ARTales"
    : "Hello,\n\nPlease find your original ARTales document attached. Keep it for your records. If you have any questions, you can reply to this email.\n\nThe ARTales team";
  // No user-controlled markup, tracking or marketing links. The original bytes
  // are sent as the TXT attachment, never re-rendered from current terms.
  const heading = r.subject.slice(10, -(reference.length + 3));
  const html = '<div lang="' + r.locale + '" style="max-width:620px;margin:auto;font-family:Georgia,serif;color:#272827">' +
    '<div style="background:#0d1528;color:#e0aa47;padding:18px 24px;font-size:26px">ARTales</div>' +
    '<div style="padding:24px;border:1px solid #e0aa47"><h1 style="font-size:22px">' + heading + '</h1>' +
    '<p style="white-space:pre-line;line-height:1.55">' + text + '</p></div></div>';
  const body = { from: MAIL_FROM, reply_to: MAIL_REPLY_TO, to: [r.recipient], subject: r.subject, text, html,
    attachments: [{ filename: "artales-" + kind + "-" + reference + ".txt",
      content: Buffer.from(r.content,"utf8").toString("base64") }] };
  return { attemptId: r.attempt_id, body, key: "artales-document/v1/" + kind + "/" + reference };
}
export type MailConfig = { VERCEL_ENV?: string; ARTALES_TRANSACTIONAL_EMAIL_ENABLED?: string;
  RESEND_API_KEY?: string; ARTALES_RESEND_WEBHOOK_SECRET?: string };
export function mailEnabled(config: MailConfig): boolean {
  return config.VERCEL_ENV === "production" && config.ARTALES_TRANSACTIONAL_EMAIL_ENABLED === "true" &&
    /^re_[A-Za-z0-9_-]+$/.test(config.RESEND_API_KEY ?? "") &&
    /^whsec_[A-Za-z0-9+/]+={0,2}$/.test(config.ARTALES_RESEND_WEBHOOK_SECRET ?? "") &&
    Buffer.from((config.ARTALES_RESEND_WEBHOOK_SECRET ?? "").slice(6),"base64").length >= 16;
}
type Outcome = "provider_accepted" | "unknown" | "not_sent";
export type MailPort = {
  claim: (reference: string, kind: MailKind) => Promise<unknown>;
  record: (attemptId: string, outcome: Outcome, providerId: string | null) => Promise<unknown>;
  request: (url: string, init: RequestInit) => Promise<Response>;
};
// Exactly one confirmed database claim can reach the provider. A timeout,
// crash or unconfirmed write is never permission to repeat the external effect.
export async function dispatchMail(reference: string, kind: MailKind, config: MailConfig, port: MailPort) {
  if (!mailEnabled(config) || !isMailId(reference) || !isMailKind(kind)) return "disabled";
  let raw: unknown;
  try { raw = await port.claim(reference,kind); } catch { return "claim_unconfirmed"; }
  if (!raw || typeof raw !== "object" || !("claimed" in raw) || raw.claimed !== true) return "not_claimed";
  const prepared = prepareMail(raw,reference,kind);
  if (!prepared) return "claim_unconfirmed";
  let outcome: Outcome = "not_sent", providerId: string | null = null;
  const started = "started_at" in raw && typeof raw.started_at === "string" ? Date.parse(raw.started_at) : NaN;
  if (mailEnabled(config) && Number.isFinite(started) && started <= Date.now() + 5000 && Date.now() - started <= 60000) {
    outcome = "unknown";
    try {
      const result = await port.request("https://api.resend.com/emails", {
        method: "POST", headers: { Authorization: "Bearer " + config.RESEND_API_KEY, "Content-Type": "application/json",
          "Idempotency-Key": prepared.key }, body: JSON.stringify(prepared.body), redirect: "error", cache: "no-store",
        signal: AbortSignal.timeout(8000),
      });
      if (result.ok) {
        const data = await result.json();
        if (isMailId(data?.id)) { outcome = "provider_accepted"; providerId = data.id.toLowerCase(); }
      }
    } catch { /* No network retry after an ambiguous outcome. */ }
  }
  try {
    const recorded = await port.record(prepared.attemptId,outcome,providerId);
    return recorded === true ? outcome : "result_unconfirmed";
  } catch { return "result_unconfirmed"; }
}
