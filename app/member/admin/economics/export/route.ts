import { requireAdmin } from "@/lib/guards";
import { getEconomicReport } from "@/lib/economicReportingServer";
import { economicReportCsv, parseEconomicPeriod } from "@/lib/economicReporting";

export const dynamic = "force-dynamic";
const noCache = { "Cache-Control": "private, no-store", "X-Content-Type-Options": "nosniff" };
export async function GET(request: Request) {
  const admin = await requireAdmin();
  const q = new URL(request.url).searchParams;
  if (q.getAll("year").length > 1 || q.getAll("month").length > 1) return new Response("Invalid period", { status: 400, headers: noCache });
  const period = parseEconomicPeriod(q.get("year") ?? undefined, q.get("month") ?? undefined);
  if (!period) return new Response("Invalid period", { status: 400, headers: noCache });
  try {
    const report = await getEconomicReport(admin.id, period);
    const filename = `artales-economics-${period.year}-${period.month === null ? "year" : String(period.month).padStart(2,"0")}.csv`;
    return new Response(economicReportCsv(report), { headers: {
      ...noCache, "Content-Type": "text/csv; charset=utf-8", "Content-Disposition": `attachment; filename="${filename}"`,
    } });
  } catch {
    return new Response("Economic report unavailable", { status: 503, headers: noCache });
  }
}
