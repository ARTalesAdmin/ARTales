"use server";

import { redirect } from "next/navigation";
import { readAuthField, authFailure } from "@/lib/authAbuse";
import { admitAuthAction } from "@/lib/authAbuseServer";
import { createClient } from "@/lib/supabase/server";
import { recordActivity } from "@/lib/activityLog";
import {
  getInviteByToken,
  generateInviteToken,
  hashInviteToken,
} from "@/lib/dbInvites";
import { requireInviteManager } from "@/lib/guards";
import { canInviteRole, normalizeRole } from "@/lib/permissions";
import { buildAppUrl } from "@/lib/appUrl";
import { ensureProfileForUser } from "@/lib/profileSync";

function normalizeEmail(value: string) {
  return value.trim().toLowerCase();
}


export async function createInvite(formData: FormData): Promise<void> {
  const profile = await requireInviteManager();
  const supabase = await createClient();

  const email = normalizeEmail(String(formData.get("email") ?? ""));
  const invitedRole = normalizeRole(
    String(formData.get("invited_role") ?? "reader"),
  );
  const note = String(formData.get("note") ?? "").trim() || null;

  if (!email || !email.includes("@")) {
    redirect("/member/invites?error=email");
  }

  if (!canInviteRole(profile, invitedRole)) {
    redirect("/member/invites?error=role");
  }

  const token = generateInviteToken();
  const tokenHash = hashInviteToken(token);
  const expiresAt = new Date(
    Date.now() + 1000 * 60 * 60 * 24 * 14,
  ).toISOString();

  const { data, error } = await supabase
    .from("invites")
    .insert({
      email,
      invited_role: invitedRole,
      token_hash: tokenHash,
      invited_by_user_id: profile.id,
      status: "pending",
      expires_at: expiresAt,
      note,
    })
    .select("id")
    .single();

  if (error) {
    console.error("Invite create error:", error);
    redirect("/member/invites?error=save");
  }

  await recordActivity({
    actorUserId: profile.id,
    action: "invite_created",
    targetType: "invite",
    targetId: data.id,
    metadata: { email, invitedRole },
  });

  const inviteUrl = buildAppUrl(`/invite/${token}`);
  redirect(
    `/member/invites?success=created&invite=${encodeURIComponent(inviteUrl)}`,
  );
}

export async function revokeInvite(inviteId: string): Promise<void> {
  const profile = await requireInviteManager();
  const supabase = await createClient();

  const { data: changed, error } = await supabase
    .from("invites")
    .update({ status: "revoked" })
    .eq("id", inviteId)
    .eq("status", "pending")
    .select("id")
    .maybeSingle();

  if (error || !changed) {
    console.error("Invite revoke error:", error);
    redirect("/member/invites?error=revoke");
  }

  await recordActivity({
    actorUserId: profile.id,
    action: "invite_revoked",
    targetType: "invite",
    targetId: changed.id,
  });

  redirect("/member/invites?success=revoked");
}

export async function registerFromInvite(
  token: string,
  formData: FormData,
): Promise<void> {
  if(typeof token!=="string"||!token||token.length>256)redirect("/login?error=invalid_input");
  const path="/invite/"+encodeURIComponent(token);
  const rawEmail=readAuthField(formData,"email"),password=readAuthField(formData,"password");
  if(rawEmail===null||password===null)redirect(authFailure(path,"invalid_input"));
  const email=normalizeEmail(rawEmail);
  if(!await admitAuthAction("inviteRegistration"))redirect(authFailure(path,"rate_limited"));
  const invite = await getInviteByToken(token);

  if (!invite || invite.status !== "pending") {
    redirect(`/invite/${token}?error=invalid`);
  }

  if (invite.expires_at && new Date(invite.expires_at).getTime() < Date.now()) {
    redirect(`/invite/${token}?error=expired`);
  }

  if (!email || email !== invite.email || !password) {
    redirect(`/invite/${token}?error=missing`);
  }

  if (password.length < 8) {
    redirect(`/invite/${token}?error=password_short`);
  }

  // A signup response without a session is not an authenticated identity.
  // The canonical trigger creates the reader profile; role acceptance requires
  // a verified email in the database, followed by authenticated synchronization.
  const supabase = await createClient();

  const { data, error } = await supabase.auth.signUp({
    email,
    password,
    options: {
      emailRedirectTo: buildAppUrl("/login?success=registered"),
      // No client-editable metadata is used to authorize the invitation.
    },
  });

  if (error) {
    console.error("Invite signUp error:", error);
    const message = error.message.toLowerCase();

    if (
      message.includes("already") ||
      message.includes("registered") ||
      message.includes("exists") ||
      message.includes("duplicate")
    ) {
      redirect(`/invite/${token}?error=already_registered`);
    }

    redirect(`/invite/${token}?error=signup&detail=${encodeURIComponent(error.message)}`);
  }

  if (!data.session) {
    redirect("/login?success=check_email_invite");
  }
  if (!data.user?.id) {
    await supabase.auth.signOut();
    redirect("/login?error=profile_save");
  }

  const ensured = await ensureProfileForUser(supabase, data.user.id);
  if (!ensured.ok || !ensured.profile) {
    await supabase.auth.signOut();
    redirect(ensured.reason === "inactive" ? "/login?error=inactive" : "/login?error=profile_save");
  }
  redirect("/onboarding");
}
