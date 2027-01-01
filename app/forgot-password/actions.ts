"use server";

import { redirect } from "next/navigation";
import { readAuthField, authFailure } from "@/lib/authAbuse";
import { admitAuthAction } from "@/lib/authAbuseServer";
import { buildAppUrl } from "@/lib/appUrl";
import { createClient } from "@/lib/supabase/server";


export async function sendForgotPasswordEmail(formData: FormData): Promise<void> {
  const rawEmail=readAuthField(formData,"email");
  if(rawEmail===null)redirect(authFailure("/forgot-password","invalid_input"));
  const email=rawEmail.trim().toLowerCase();

  if (!email) {
    redirect("/forgot-password?error=missing");
  }

  if(!await admitAuthAction("recoveryMail"))redirect(authFailure("/forgot-password","rate_limited"));
  const supabase = await createClient();
  const { error } = await supabase.auth.resetPasswordForEmail(email, {
    redirectTo: buildAppUrl("/auth/callback?next=/reset-password"),
  });

  if (error) {
    console.error("Forgot password e-mail failed:", error);
    redirect("/forgot-password?error=send");
  }

  redirect("/forgot-password?success=sent");
}
