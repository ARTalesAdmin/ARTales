"use server"

import { redirect } from "next/navigation"
import { createClient } from "@/lib/supabase/server"
import { requireMemberZoneAccess } from "@/lib/guards"

function normalizeHandle(value: string) {
  return value.trim().toLowerCase()
}

export async function completeProfile(formData: FormData): Promise<void> {
  const handle = normalizeHandle(String(formData.get("handle") ?? ""))
  const displayName = String(formData.get("display_name") ?? "").trim()

  if (!handle || !displayName) {
    redirect("/member?error=missing")
  }

  const handleIsValid = /^[a-z0-9_-]{3,32}$/.test(handle)

  if (!handleIsValid) {
    redirect("/member?error=handle")
  }

  const profile = await requireMemberZoneAccess()
  const supabase = await createClient()

  const { data: updated, error } = await supabase
    .from("profiles")
    .update({
      handle,
      display_name: displayName,
    })
    .eq("id", profile.id)
    .eq("is_active", true)
    .select("id")
    .maybeSingle()

  if (error || !updated) {
    const isConflict =
      error?.message?.toLowerCase().includes("duplicate") ||
      error?.message?.toLowerCase().includes("unique")

    if (isConflict) {
      redirect("/member?error=handle_taken")
    }

    redirect("/member?error=save")
  }

  redirect("/member")
}

export async function updateDisplayName(formData: FormData): Promise<void> {
  const displayName = String(formData.get("display_name") ?? "").trim()

  if (!displayName) {
    redirect("/member?error=display_name_missing")
  }

  const profile = await requireMemberZoneAccess()
  const supabase = await createClient()

  const { data: updated, error } = await supabase
    .from("profiles")
    .update({
      display_name: displayName,
    })
    .eq("id", profile.id)
    .eq("is_active", true)
    .select("id")
    .maybeSingle()

  if (error || !updated) {
    redirect("/member?error=display_name_save")
  }

  redirect("/member?success=display_name")
}


export async function logout(): Promise<void> {
  const supabase = await createClient()
  await supabase.auth.signOut()
  redirect("/login")
}