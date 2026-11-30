"use server";

import { redirect } from "next/navigation";
import { requireMemberZoneAccess } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { recordActivity } from "@/lib/activityLog";

export async function acknowledgeWorkFeedbackAction(formData: FormData): Promise<void> {
  const profile = await requireMemberZoneAccess();
  const feedbackId = String(formData.get("feedback_id") ?? "");

  if (!feedbackId) {
    redirect("/member/community?feedback=invalid");
  }

  const admin = createAdminClient();
  const { data: acknowledged, error } = await admin
    .from("work_feedback")
    .update({
      status: "acknowledged",
      acknowledged_at: new Date().toISOString(),
      acknowledged_by_user_id: profile.id,
      updated_at: new Date().toISOString(),
    })
    .eq("id", feedbackId)
    .eq("status", "new")
    .select("id")
    .maybeSingle();

  if (error) {
    console.error("Work feedback acknowledge failed:", error);
    redirect("/member/community?feedback=error");
  }

  if (!acknowledged) redirect("/member/community?feedback=acknowledged");

  await recordActivity({
    actorUserId: profile.id,
    targetType: "work_feedback",
    targetId: acknowledged.id,
    action: "work_feedback_acknowledged",
    metadata: { source: "member_community_v097d" },
  });

  redirect("/member/community?feedback=acknowledged");
}
