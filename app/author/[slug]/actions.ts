"use server";

import { redirect } from "next/navigation";
import { requireAuthenticatedProfile } from "@/lib/guards";
import { createClient } from "@/lib/supabase/server";
import { recordActivity } from "@/lib/activityLog";

export async function followAuthorAction(formData: FormData): Promise<void> {
  const authorId = String(formData.get("author_id") ?? "");
  const slug = String(formData.get("slug") ?? "");

  const user = await requireAuthenticatedProfile(`/login?next=/author/${encodeURIComponent(slug)}`);
  if (!authorId || !slug) redirect("/authors");

  const supabase = await createClient();
  const { data: followed, error } = await supabase.from("author_follows").upsert(
    {
      user_id: user.id,
      author_id: authorId,
      notification_level: "new_releases",
      updated_at: new Date().toISOString(),
    },
    { onConflict: "user_id,author_id", ignoreDuplicates: true },
  ).select("author_id").maybeSingle();

  if (error) {
    console.error("Follow author failed:", error);
    redirect(`/author/${slug}?follow=error`);
  }

  if (!followed) redirect(`/author/${slug}?follow=ok`);

  await recordActivity({
    actorUserId: user.id,
    targetType: "author",
    targetId: followed.author_id,
    action: "author_followed",
    metadata: { source: "community_v097" },
  });

  redirect(`/author/${slug}?follow=ok`);
}

export async function unfollowAuthorAction(formData: FormData): Promise<void> {
  const authorId = String(formData.get("author_id") ?? "");
  const slug = String(formData.get("slug") ?? "");

  const user = await requireAuthenticatedProfile(`/login?next=/author/${encodeURIComponent(slug)}`);
  if (!authorId || !slug) redirect("/authors");

  const supabase = await createClient();
  const { data: removed, error } = await supabase
    .from("author_follows")
    .delete()
    .eq("user_id", user.id)
    .eq("author_id", authorId)
    .select("author_id")
    .maybeSingle();

  if (error) {
    console.error("Unfollow author failed:", error);
    redirect(`/author/${slug}?follow=error`);
  }

  if (!removed) redirect(`/author/${slug}?follow=removed`);

  await recordActivity({
    actorUserId: user.id,
    targetType: "author",
    targetId: removed.author_id,
    action: "author_unfollowed",
    metadata: { source: "community_v097" },
  });

  redirect(`/author/${slug}?follow=removed`);
}
