import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { buildMarketingReport, collectReportRows, ReportReadError, validWorkSlug, type MarketingPeriod, type PageEvent, type ConfirmedCandidate, type WorkInfo } from "@/lib/marketingReporting";

// Only used by the guarded admin page and export. Service reads are projected
// to the minimum fields required for the aggregate; no personal/bank details.
export async function getMarketingReport(period: MarketingPeriod) {
  const db = createAdminClient();
  const options = (first:boolean) => first ? { count:"exact" as const } : {};
  const [events,profiles,intents,orders] = await Promise.all([
    period.telemetryStart ? collectReportRows<PageEvent>((offset,limit,first) => db.from("page_views")
      .select("id,session_id,created_at,referrer,environment,event_type,entity_type,entity_slug",options(first))
      .gte("created_at",period.telemetryStart!).lt("created_at",period.cutoff)
      .order("created_at").order("id").range(offset,offset+limit-1)) : Promise.resolve([] as PageEvent[]),
    collectReportRows<{id:string;created_at:string}>((offset,limit,first) => db.from("profiles")
      .select("id,created_at",options(first)).eq("role","reader").gte("created_at",period.start).lt("created_at",period.cutoff)
      .order("created_at").order("id").range(offset,offset+limit-1)),
    collectReportRows<{id:string;created_at:string}>((offset,limit,first) => db.from("purchase_intents")
      .select("id,created_at",options(first)).gte("created_at",period.start).lt("created_at",period.cutoff)
      .order("created_at").order("id").range(offset,offset+limit-1)),
    collectReportRows<ConfirmedCandidate>((offset,limit,first) => db.from("orders")
      .select("id,fulfilled_at,provider,currency,total_amount_cents,proof_order:metadata->economic_payment_v1->>order_id,proof_provider:metadata->economic_payment_v1->>provider,proof_currency:metadata->economic_payment_v1->>currency,proof_amount:metadata->economic_payment_v1->amount_minor,proof_method:metadata->economic_payment_v1->>verification_method,fulfillment_order:metadata->economic_fulfillment_v1->>order_id,fulfillment_ok:metadata->economic_fulfillment_v1->ok",options(first))
      .eq("provider","manual_qr").not("provider_payment_id","is",null).neq("provider_payment_id","")
      .gte("fulfilled_at",period.start).lt("fulfilled_at",period.cutoff)
      .order("fulfilled_at").order("id").range(offset,offset+limit-1))
  ]);
  const slugs = [...new Set(events.filter(e=>e.entity_type==="work" && ["work_detail_view","reader_open"].includes(e.event_type??"")).map(e=>e.entity_slug).filter(validWorkSlug))];
  if(slugs.length>5000)throw new ReportReadError("too_large");
  const works:WorkInfo[]=[];
  for(let i=0;i<slugs.length;i+=100){
    works.push(...await collectReportRows<WorkInfo & {id:string}>((offset,limit,first)=>db.from("works")
      .select("id,slug,title,title_cs,title_en",options(first)).eq("status","published").in("slug",slugs.slice(i,i+100))
      .order("id").range(offset,offset+limit-1)));
  }
  return buildMarketingReport(period,events,works,{profiles,intents,orders},new Date().toISOString());
}
