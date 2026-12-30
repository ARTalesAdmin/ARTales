"use server";

import { redirect } from "next/navigation";
import { readAuthField, authFailure } from "@/lib/authAbuse";
import { admitAuthAction } from "@/lib/authAbuseServer";
import { createClient } from "@/lib/supabase/server";

export async function resetPassword(formData: FormData): Promise<void> {
  const password=readAuthField(formData,"password");
  const passwordConfirm=readAuthField(formData,"password_confirm");
  if(password===null||passwordConfirm===null)redirect(authFailure("/reset-password","invalid_input"));

  if (!password || !passwordConfirm) {
    redirect("/reset-password?error=missing");
  }

  if (password !== passwordConfirm) {
    redirect("/reset-password?error=mismatch");
  }

  if (password.length < 8) {
    redirect("/reset-password?error=short");
  }

  if(!await admitAuthAction("resetPassword"))redirect(authFailure("/reset-password","rate_limited"));
  const supabase = await createClient();
  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser();

  if (userError || !user) {
    redirect("/reset-password?error=session");
  }

  const { error } = await supabase.auth.updateUser({ password });

  if (error) {
    console.error("Reset password update failed:", error);
    redirect("/reset-password?error=save");
  }

  redirect("/login?success=password_reset");
}
