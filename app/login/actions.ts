"use server";

import { redirect } from "next/navigation";
import { readAuthField, authFailure, safeAuthNext } from "@/lib/authAbuse";
import { admitAuthAction } from "@/lib/authAbuseServer";
import { createClient } from "@/lib/supabase/server";
import { normalizeRole } from "@/lib/permissions";
import { ensureProfileForUser } from "@/lib/profileSync";
import { isProfileComplete } from "@/lib/profileValidation";


export async function login(formData: FormData): Promise<void> {
  const rawEmail=readAuthField(formData,"email");
  const password=readAuthField(formData,"password");
  const rawNext=readAuthField(formData,"next");
  if(rawEmail===null||password===null||rawNext===null)redirect(authFailure("/login","invalid_input"));
  const email=rawEmail.trim().toLowerCase();
  const next=safeAuthNext(rawNext.trim());

  if (!email || !password) {
    redirect("/login?error=missing");
  }

  if(!await admitAuthAction("login"))redirect(authFailure("/login","rate_limited",next));
  const supabase = await createClient();

  const { data, error } = await supabase.auth.signInWithPassword({
    email,
    password,
  });

  if (error) {
    const message = error.message.toLowerCase();
    if (message.includes("email") && message.includes("confirm")) {
      redirect("/login?error=confirm_email");
    }
    redirect("/login?error=invalid");
  }

  if (!data.user || !data.session) {
    redirect("/login?error=invalid");
  }

  const ensured = await ensureProfileForUser(supabase, data.user.id);

  if (!ensured.ok || !ensured.profile) {
    await supabase.auth.signOut();
    if (ensured.reason === "inactive") redirect("/login?error=inactive");
    console.error("Profile/invite ensure after login failed:", ensured.reason);
    redirect("/login?error=profile_save");
  }

  const profile = ensured.profile;

  if (!isProfileComplete(profile)) {
    redirect(`/onboarding${next ? `?next=${encodeURIComponent(next)}` : ""}`);
  }

  if (next) {
    redirect(next);
  }

  const role = normalizeRole(profile.role);
  redirect(role === "reader" ? "/account" : "/member");
}
