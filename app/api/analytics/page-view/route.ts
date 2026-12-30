import { NextResponse } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { classifyPageView } from "@/lib/analytics";
import { hasAnalyticsConsent } from "@/lib/analyticsConsent";
import { abuseResponse, JSON_LIMITS } from "@/lib/abuseGuard";
import { readBoundedJson } from "@/lib/boundedJson";
import { parseAnalyticsInput } from "@/lib/analyticsInput";

const ok=()=>NextResponse.json({ok:true},{headers:{"Cache-Control":"private, no-store"}});
export async function POST(request:Request) {
  if(!hasAnalyticsConsent(request.headers.get("cookie")??""))return ok();
  const body=await readBoundedJson(request,JSON_LIMITS.analytics);
  if(!body.ok)return abuseResponse(body.rejection);
  const input=parseAnalyticsInput(body.value);
  if(!input)return ok();
  const {path,sessionId,referrer}=input;
  const classification=classifyPageView(path);
  if(classification.eventType==="api_ignored")return ok();
  try{
    const supabase=await createClient();
    const {data:authData}=await supabase.auth.getUser();
    const admin=createAdminClient();
    await admin.from("page_views").insert({
      session_id:sessionId,user_id:authData.user?.id??null,path,referrer,
      user_agent:request.headers.get("user-agent")?.slice(0,500)??null,
      environment:classification.environment,event_type:classification.eventType,
      entity_type:classification.entityType,entity_slug:classification.entitySlug,
    });
  }catch{
    // Do not log request content, credentials, origins or identifiers.
    console.error("Page view tracking failed");
  }
  return ok();
}
