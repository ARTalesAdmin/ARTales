"use server";

import { redirect } from "next/navigation";
import { requireAuthenticatedProfile } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";

export async function unfollowAuthorFromAccountAction(formData: FormData): Promise<void> {
  const user = await requireAuthenticatedProfile("/login?next=/account/community");
  const followId = String(formData.get("follow_id") ?? "");
  const authorId = String(formData.get("author_id") ?? "");

  if (!followId || !authorId) {
    redirect("/account/community?follow=invalid");
  }

  const admin = createAdminClient();
  const { error } = await admin
    .from("author_follows")
    .delete()
    .eq("id", followId)
    .eq("user_id", user.id);

  if (error) {
    console.error("Account author unfollow failed:", error);
    redirect("/account/community?follow=error");
  }

  await admin.from("activity_log").insert({
    actor_user_id: user.id,
    target_type: "author",
    target_id: authorId,
    action: "author_unfollowed",
    metadata: { source: "account_community_v097d" },
  });

  redirect("/account/community?follow=removed");
}
