export type ContactChannel = "email" | "inbox";
export function parseContactChannel(value: unknown): ContactChannel | null {
  return value === "email" || value === "inbox" ? value : null;
}
