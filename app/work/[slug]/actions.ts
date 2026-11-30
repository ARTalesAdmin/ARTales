"use server";

import { redirect } from "next/navigation";
import { requireAuthenticatedProfile } from "@/lib/guards";
import { createClient } from "@/lib/supabase/server";
import { recordActivity } from "@/lib/activityLog";
import type { WorkFeedbackType } from "@/lib/community";

const allowedFeedbackTypes: WorkFeedbackType[] = ["general", "correction", "translation", "formatting", "rights", "comment"];

export async function submitWorkFeedback(formData: FormData): Promise<void> {
  const workId = String(formData.get("work_id") ?? "");
  const slug = String(formData.get("slug") ?? "");
  const rawType = String(formData.get("feedback_type") ?? "general") as WorkFeedbackType;
  const feedbackType = allowedFeedbackTypes.includes(rawType) ? rawType : "general";
  const body = String(formData.get("body") ?? "").trim();

  const user = await requireAuthenticatedProfile(`/login?next=/work/${encodeURIComponent(slug)}`);
  if (!workId || !slug) redirect("/gallery");

  if (body.length < 3 || body.length > 4000) {
    redirect(`/work/${slug}?feedback=invalid`);
  }

  const supabase = await createClient();
  const { data: submitted, error } = await supabase.from("work_feedback").insert({
    user_id: user.id,
    work_id: workId,
    feedback_type: feedbackType,
    body,
    status: "new",
    visibility: "editorial",
    source_path: `/work/${slug}`,
  }).select("work_id").single();

  if (error || !submitted) {
    console.error("Submit work feedback failed:", error);
    redirect(`/work/${slug}?feedback=error`);
  }

  await recordActivity({
    actorUserId: user.id,
    targetType: "work",
    targetId: submitted.work_id,
    action: "work_feedback_submitted",
    metadata: { feedback_type: feedbackType, source: "community_v097" },
  });

  redirect(`/work/${slug}?feedback=sent`);
}
