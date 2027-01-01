import { requireAdmin } from "@/lib/guards";
import { marketingReportCsv, parseMarketingPeriod, ReportReadError } from "@/lib/marketingReporting";
import { getMarketingReport } from "@/lib/marketingReportingServer";

export const dynamic = "force-dynamic";
const headers = { "Cache-Control":"private, no-store", "X-Content-Type-Options":"nosniff" };
export async function GET(request:Request) {
  await requireAdmin();
  const params=new URL(request.url).searchParams;
  const from=params.getAll("from"),to=params.getAll("to");
  const period=from.length>1||to.length>1?null:parseMarketingPeriod(from[0],to[0]);
  if(!period)return new Response("Invalid reporting period.",{status:400,headers});
  try {
    const report=await getMarketingReport(period);
    return new Response(marketingReportCsv(report),{headers:{...headers,"Content-Type":"text/csv; charset=utf-8","Content-Disposition":'attachment; filename="artales-marketing-'+period.from+'-'+period.to+'.csv"'}});
  }catch(error){
    const tooLarge=error instanceof ReportReadError&&error.code==="too_large";
    return new Response(tooLarge?"Reporting period exceeds the safe row limit. Choose a shorter period.":"Report unavailable. Try again later.",{status:tooLarge?422:503,headers});
  }
}
