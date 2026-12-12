// Pure validation of the database aggregate contract. No silent zero or
// imprecise JavaScript number for missing, negative or unsafe values.
export type WalletTotals = {
  creditBalance: number;
  ledgerCreditBalance: number;
  heldCreditBalance: number;
  memberUnlockBalance: number;
  heldMemberUnlocks: number;
  libraryAccess: boolean;
  membershipPauseCount: number;
  giftedAt: number;
  patronageTotalAt: number;
  membership: {
    starts_at: string;
    expires_at: string | null;
    metadata: Record<string, unknown> | null;
  } | null;
};
function record(value: unknown): Record<string, unknown> | null {
  return typeof value === "object" && value !== null && !Array.isArray(value)
    ? value as Record<string, unknown> : null;
}
function exactTotal(value: unknown): number {
  if (typeof value !== "string" || !/^\d+$/.test(value)) throw new Error("Invalid wallet total");
  const n = Number(value);
  if (!Number.isSafeInteger(n) || n < 0) throw new Error("Wallet total outside safe range");
  return n;
}
export function parseWalletTotals(value: unknown): WalletTotals {
  const row = record(value);
  if (!row || row.ok !== true) throw new Error("Wallet totals unavailable");
  let membership: WalletTotals["membership"] = null;
  if (row.membership !== null) {
    const m = record(row.membership);
    if (!m || typeof m.starts_at !== "string" ||
        (m.expires_at !== null && typeof m.expires_at !== "string") ||
        (m.metadata !== null && !record(m.metadata))) throw new Error("Invalid membership snapshot");
    membership = {starts_at: m.starts_at, expires_at: m.expires_at as string | null, metadata: record(m.metadata)};
  }
  const ledgerCreditBalance = exactTotal(row.at_credit_balance);
  const heldCreditBalance = exactTotal(row.held_at_credit);
  const creditBalance = exactTotal(row.available_at_credit);
  if (heldCreditBalance > ledgerCreditBalance || creditBalance !== ledgerCreditBalance - heldCreditBalance) {
    throw new Error("Inconsistent wallet hold totals");
  }
  if(typeof row.library_access!=="boolean")throw new Error("Invalid library access");
  return {
    creditBalance, ledgerCreditBalance, heldCreditBalance,
    heldMemberUnlocks: exactTotal(row.held_member_unlocks),
    libraryAccess: row.library_access,
    membershipPauseCount: exactTotal(row.membership_pause_count),
    memberUnlockBalance: exactTotal(row.member_unlock_balance),
    giftedAt: exactTotal(row.gifted_at),
    patronageTotalAt: exactTotal(row.patronage_total_at),
    membership,
  };
}
export function readGrantOutcome(value: unknown, allowedCodes: readonly string[], idKey: "entitlement_id" | "request_id") {
  const result = record(value);
  if (!result || result.ok !== true || typeof result.code !== "string" ||
      !allowedCodes.includes(result.code) || typeof result[idKey] !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(result[idKey])) {
    throw new Error(typeof result?.code === "string" ? result.code : "invalid_grant_response");
  }
  return {code: result.code, id: result[idKey] as string};
}

export function parseEffectiveReaderAccess(value:unknown,userId:string,workId:string){
 const r=record(value);
 if(!r||r.ok!==true||r.user_id!==userId||r.work_id!==workId||
   typeof r.internal_access!=="boolean"||typeof r.direct_access!=="boolean"||typeof r.library_access!=="boolean")
   throw new Error("Effective access unavailable");
 return {internalAccess:r.internal_access,directAccess:r.direct_access,libraryAccess:r.library_access};
}
