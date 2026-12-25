import { isInboxId } from "./inboxContract";
export const WITHDRAWAL_WEB_OPEN: boolean = false; // Requires tested durable acknowledgement delivery and abuse controls before release.
export type WithdrawalFields = { requestId: string; name: string; contract: string; email: string; locale: "cs" | "en" };
export type WithdrawalReceipt = { id: string; received_at: string; acknowledgement: string; sha256: string };
export type WithdrawalState = { status: "idle" | "invalid" | "unavailable" | "unconfirmed" } | { status: "received"; receipt: WithdrawalReceipt };
export function parseWithdrawalFields(form: FormData): WithdrawalFields | null {
  const field = (key: string) => {
    const values = form.getAll(key);
    return values.length === 1 && typeof values[0] === "string" ? values[0].trim() : "";
  };
  const requestId = field("request_id"), name = field("name"), contract = field("contract"), email = field("email"), locale = field("locale");
  const hasControl = (value: string) => Array.from(value).some(ch => ch.charCodeAt(0) < 32 || ch.charCodeAt(0) === 127);
  if (!isInboxId(requestId) || !name || name.length > 200 || hasControl(name) || !contract || contract.length > 1200 || contract.includes("\0") ||
    email.length > 254 || !/^[^\s@<>]+@[^\s@<>]+\.[^\s@<>]+$/.test(email) || hasControl(email) || (locale !== "cs" && locale !== "en")) return null;
  return { requestId: requestId.toLowerCase(), name, contract, email, locale };
}
