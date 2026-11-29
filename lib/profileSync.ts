import type { SupabaseClient } from "@supabase/supabase-js";
import type { ArtalesRole } from "@/lib/permissions";
import { normalizeDisplayName, normalizeHandle, validateHandle } from "@/lib/profileValidation";

type ProfileRow = {
  id: string;
  email: string | null;
  role: ArtalesRole;
  is_active: boolean | null;
  handle: string | null;
  display_name: string | null;
  invite_id: string | null;
  invited_by_user_id: string | null;
  profile_completed_at: string | null;
};

export type EnsureProfileResult = {
  ok: boolean;
  reason?: string;
  profile?: ProfileRow;
  acceptedInviteId?: string | null;
  inviteConflict?: boolean;
};

export type CompleteOnboardingResult = EnsureProfileResult & {
  onboardingComplete?: boolean;
};

type IdentityOperation =
  | { kind: "ensure" }
  | { kind: "onboarding"; displayName: string; handle: string };

const roles = new Set(["admin", "editor", "member", "reader"]);
const knownReasons = new Set(["inactive", "not_authenticated", "missing_email", "missing", "handle", "handle_taken"]);
const profileProjection = "id,email,role,is_active,handle,display_name,invite_id,invited_by_user_id,profile_completed_at";

// This adapter must only be released after independent verification of the
// A2.2 migration. All authority stays in the self-scoped RPC (auth.uid()).
// The caller's verified Supabase session is the only credential.
async function syncIdentity(
  client: SupabaseClient,
  operation: IdentityOperation,
  expectedUserId?: string,
): Promise<EnsureProfileResult> {
  const { data: { user }, error: authError } = await client.auth.getUser();
  if (authError || !user || (expectedUserId && user.id !== expectedUserId)) {
    return { ok: false, reason: "missing_user" };
  }

  const { data, error } = operation.kind === "ensure"
    ? await client.rpc("artales_ensure_profile_after_login_v082")
    : await client.rpc("artales_complete_onboarding_v082", {
        display_name_input: operation.displayName,
        handle_input: operation.handle,
      });
  if (error) {
    console.error("Identity RPC failed:", error.code);
    return { ok: false, reason: "profile_upsert_failed" };
  }
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return { ok: false, reason: "profile_upsert_failed" };
  }
  if (data.ok !== true) {
    const reason = typeof data.reason === "string" && knownReasons.has(data.reason)
      ? data.reason : "profile_upsert_failed";
    return { ok: false, reason };
  }
  // Reject unexpected/legacy response shape. This is a response check, not a
  // substitute for the database-first deployment gate.
  if (!roles.has(data.role) || typeof data.inviteConflict !== "boolean" ||
      !(data.acceptedInviteId === null || typeof data.acceptedInviteId === "string")) {
    return { ok: false, reason: "profile_upsert_failed" };
  }

  const { data: saved, error: profileError } = await client
    .from("profiles")
    .select(profileProjection)
    .eq("id", user.id)
    .maybeSingle();
  if (profileError || !saved || saved.id !== user.id || !roles.has(saved.role)) {
    if (profileError) console.error("Identity profile read failed:", profileError.code);
    return { ok: false, reason: "profile_missing_after_upsert" };
  }
  if (saved.is_active !== true) return { ok: false, reason: "inactive" };
  const profile = saved as ProfileRow;
  return { ok: true, profile, acceptedInviteId: data.acceptedInviteId, inviteConflict: data.inviteConflict };
}

export async function ensureProfileForUser(
  client: SupabaseClient,
  expectedUserId?: string,
): Promise<EnsureProfileResult> {
  return syncIdentity(client, { kind: "ensure" }, expectedUserId);
}

export async function completeOnboardingForUser(
  client: SupabaseClient,
  input: { displayName: string; handle: string },
): Promise<CompleteOnboardingResult> {
  const displayName = normalizeDisplayName(input.displayName);
  const handle = normalizeHandle(input.handle);
  if (!displayName || !handle) return { ok: false, reason: "missing" };
  if (!validateHandle(handle)) return { ok: false, reason: "handle" };

  const result = await syncIdentity(client, { kind: "onboarding", displayName, handle });
  if (!result.ok || !result.profile) return result;
  if (!result.profile.handle || !result.profile.display_name || !result.profile.profile_completed_at) {
    return { ok: false, reason: "profile_incomplete_after_update" };
  }
  return { ...result, onboardingComplete: true };
}
