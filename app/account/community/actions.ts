"use server";

import { redirect } from "next/navigation";
import { requireAuthenticatedProfile } from "@/lib/guards";
import { createClient } from "@/lib/supabase/server";
import { recordActivity } from "@/lib/activityLog";

export async function unfollowAuthorFromAccountAction(formData: FormData): Promise<void> {
  const user = await requireAuthenticatedProfile("/login?next=/account/community");
  const followId = String(formData.get("follow_id") ?? "");
  const authorId = String(formData.get("author_id") ?? "");

  if (!followId || !authorId) {
    redirect("/account/community?follow=invalid");
  }

  const supabase = await createClient();
  const { data: removed, error } = await supabase
    .from("author_follows")
    .delete()
    .eq("id", followId)
    .eq("user_id", user.id)
    .eq("author_id", authorId)
    .select("author_id")
    .maybeSingle();

  if (error) {
    console.error("Account author unfollow failed:", error);
    redirect("/account/community?follow=error");
  }

  if (!removed) redirect("/account/community?follow=removed");

  await recordActivity({
    actorUserId: user.id,
    targetType: "author",
    targetId: removed.author_id,
    action: "author_unfollowed",
    metadata: { source: "account_community_v097d" },
  });

  redirect("/account/community?follow=removed");
}
