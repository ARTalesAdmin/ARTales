"use server";

import { redirect } from "next/navigation";
import { readAuthField, authFailure, safeAuthNext } from "@/lib/authAbuse";
import { admitAuthAction } from "@/lib/authAbuseServer";
import { createClient } from "@/lib/supabase/server";
import { ensureProfileForUser } from "@/lib/profileSync";



export async function registerReader(formData: FormData): Promise<void> {
  const rawEmail=readAuthField(formData,"email");
  const password=readAuthField(formData,"password");
  const rawNext=readAuthField(formData,"next");
  if(rawEmail===null||password===null||rawNext===null)redirect(authFailure("/register","invalid_input"));
  const email=rawEmail.trim().toLowerCase();
  const next=safeAuthNext(rawNext.trim());

  if (!email || !password) {
    redirect("/register?error=missing");
  }

  if (password.length < 8) {
    redirect("/register?error=password_short");
  }

  if(!await admitAuthAction("registration"))redirect(authFailure("/register","rate_limited",next));
  const supabase = await createClient();
  const { data, error } = await supabase.auth.signUp({
    email,
    password,
    options: {
      data: {
        role: "reader",
      },
    },
  });

  if (error || !data.user) {
    console.error("Reader registration error:", error);
    redirect("/register?error=signup");
  }

  if (data.session) {
    const ensured = await ensureProfileForUser(supabase, data.user.id);
    if (!ensured.ok || !ensured.profile) {
      await supabase.auth.signOut();
      redirect(ensured.reason === "inactive" ? "/login?error=inactive" : "/login?error=profile_save");
    }
    redirect(next || "/onboarding");
  }

  redirect("/login?success=registered");
}
