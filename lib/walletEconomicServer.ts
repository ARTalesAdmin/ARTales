import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { parseWalletTotals } from "@/lib/walletEconomicContract";

// Internal server helper: callers bind userId to their authenticated profile.
// SQL rechecks active account and returns all ledger rows as aggregate totals.
export async function readWalletTotals(userId: string) {
  const { data, error } = await createAdminClient().rpc("artales_read_wallet_totals", {p_user_id: userId});
  if (error) {
    console.error("Wallet totals RPC failed:", error.code);
    throw new Error("Wallet totals unavailable");
  }
  return parseWalletTotals(data);
}
