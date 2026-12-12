"use server";

import { redirect } from "next/navigation";
import { requireMemberZoneAccess } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { grantOnlineReadEntitlement } from "@/lib/entitlements";
import { normalizeRole } from "@/lib/permissions";
import { readGrantOutcome } from "@/lib/walletEconomicContract";

function normalizeLookup(value: FormDataEntryValue | null) {
  return String(value ?? "").trim();
}

async function requireInternalProfile() {
  const profile = await requireMemberZoneAccess();
  return { profile, role: normalizeRole(profile.role) };
}

function literalLike(value: string) {
  return value.replace(/[\\%_*]/g, character => "\\" + character);
}

async function resolveReader(admin: ReturnType<typeof createAdminClient>, lookup: string) {
  const normalized = lookup.trim().toLowerCase().replace(/^@/, "");
  if (!normalized) throw new Error("Missing reader lookup.");

  const matches = await Promise.all(["email", "handle"].map(column =>
    admin.from("profiles").select("id, email, handle, display_name, role, is_active")
      .ilike(column, literalLike(normalized)).limit(2)));
  if (matches.some(result => result.error)) throw new Error("Reader lookup failed.");
  const data = [...new Map(matches.flatMap(result => result.data ?? []).map(row => [row.id, row])).values()];
  if (!data || data.length === 0) throw new Error("Reader was not found.");
  if (data.length > 1) throw new Error("Reader lookup is ambiguous. Use exact e-mail or handle.");
  if (data[0].is_active !== true) throw new Error("Reader profile is inactive.");

  return data[0];
}

async function resolveWork(admin: ReturnType<typeof createAdminClient>, lookup: string) {
  const normalized = lookup.trim().toLowerCase();
  if (!normalized) throw new Error("Missing work lookup.");

  const matches = await Promise.all(["slug", "title"].map(column =>
    admin.from("works").select("id, title, slug, status")
      .ilike(column, literalLike(normalized)).limit(2)));
  if (matches.some(result => result.error)) throw new Error("Work lookup failed.");
  const data = [...new Map(matches.flatMap(result => result.data ?? []).map(row => [row.id, row])).values()];
  if (!data || data.length === 0) throw new Error("Work was not found.");
  if (data.length > 1) throw new Error("Work lookup is ambiguous. Use exact slug.");

  return data[0];
}

export async function requestOnlineReadGrant(formData: FormData): Promise<void> {
  const { profile, role } = await requireInternalProfile();

  if (role !== "editor" && role !== "admin") {
    redirect("/member/entitlements?error=not_allowed");
  }

  const readerLookup = normalizeLookup(formData.get("reader_lookup"));
  const workLookup = normalizeLookup(formData.get("work_lookup"));
  const note = normalizeLookup(formData.get("note"));

  if (!readerLookup || !workLookup) {
    redirect("/member/entitlements?error=missing_request_fields");
  }

  const admin = createAdminClient();

  try {
    const [reader, work] = await Promise.all([
      resolveReader(admin, readerLookup),
      resolveWork(admin, workLookup),
    ]);

    const { data, error } = await admin.rpc("artales_request_online_read_grant", {
      p_actor_id: profile.id, p_user_id: reader.id, p_work_id: work.id, p_note: note || null,
    });
    if (error) throw new Error("Request RPC failed");
    readGrantOutcome(data, ["request_created", "request_exists"], "request_id");
  } catch (error) {
    console.error("Entitlement recommendation failed:", error);
    redirect("/member/entitlements?error=request_failed");
  }

  redirect("/member/entitlements?success=request_created");
}

export async function grantOnlineReadAsAdmin(formData: FormData): Promise<void> {
  const { profile, role } = await requireInternalProfile();

  if (role !== "admin") {
    redirect("/member/entitlements?error=admin_required");
  }

  const readerLookup = normalizeLookup(formData.get("reader_lookup"));
  const workLookup = normalizeLookup(formData.get("work_lookup"));
  const note = normalizeLookup(formData.get("note"));

  if (!readerLookup || !workLookup) {
    redirect("/member/entitlements?error=missing_grant_fields");
  }

  const admin = createAdminClient();
  let outcome: string;

  try {
    const [reader, work] = await Promise.all([
      resolveReader(admin, readerLookup),
      resolveWork(admin, workLookup),
    ]);

    const result = await grantOnlineReadEntitlement({
      userId: String(reader.id),
      workId: String(work.id),
      source: "manual_grant",
      grantedByUserId: profile.id,
      note: note || "Admin manual online read grant.",
    });
    outcome = result.code;
  } catch (error) {
    console.error("Admin entitlement grant failed:", error);
    redirect("/member/entitlements?error=grant_failed");
  }

  redirect(outcome === "already_granted" ? "/member/entitlements?success=grant_preserved" : "/member/entitlements?success=grant_created");
}

async function reviewEntitlementRequest(formData: FormData, decision: "approved" | "rejected") {
  const { profile, role } = await requireInternalProfile();
  if (role !== "admin") redirect("/member/entitlements?error=admin_required");
  const requestId = normalizeLookup(formData.get("request_id"));
  const adminNote = normalizeLookup(formData.get("admin_note"));
  if (!requestId) redirect("/member/entitlements?error=missing_request");

  let preserved = false;
  try {
    const { data, error } = await createAdminClient().rpc("artales_review_entitlement_request", {
      p_actor_id: profile.id, p_request_id: requestId, p_decision: decision, p_admin_note: adminNote || null,
    });
    if (error) throw new Error("Review RPC failed");
    readGrantOutcome(data, [decision], "request_id");
    preserved = decision === "approved" && data?.grant_outcome === "already_granted";
  } catch (error) {
    console.error("Entitlement review failed:", error);
    redirect(decision === "approved" ? "/member/entitlements?error=approve_failed" : "/member/entitlements?error=reject_failed");
  }
  redirect(decision === "rejected" ? "/member/entitlements?success=request_rejected" :
    preserved ? "/member/entitlements?success=request_approved_preserved" : "/member/entitlements?success=request_approved");
}
export async function approveEntitlementRequest(formData: FormData): Promise<void> {
  await reviewEntitlementRequest(formData, "approved");
}
export async function rejectEntitlementRequest(formData: FormData): Promise<void> {
  await reviewEntitlementRequest(formData, "rejected");
}
