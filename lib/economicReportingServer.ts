import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { parseEconomicReport, type EconomicPeriod } from "@/lib/economicReporting";

// Only trusted server callers may pass the ID returned by requireAdmin.
// SQL also checks the active administrator and denies browser roles.
export async function getEconomicReport(actorId: string, period: EconomicPeriod) {
  const { data, error } = await createAdminClient().rpc("artales_economic_report", {
    p_actor_id: actorId,
    p_year: period.year,
    p_month: period.month,
  });
  if (error) throw new Error("economic_report_unavailable");
  return parseEconomicReport(data, period);
}
