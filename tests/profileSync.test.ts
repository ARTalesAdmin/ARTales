import { test } from "node:test";
import assert from "node:assert/strict";
import { createClient, type User } from "@supabase/supabase-js";
import { ensureProfileForUser, completeOnboardingForUser } from "../lib/profileSync";

const id = "11111111-1111-4111-8111-111111111111";
const otherId = "22222222-2222-4222-8222-222222222222";
const user: User = { id, aud: "authenticated", created_at: "2026-01-01T00:00:00Z", app_metadata: {}, user_metadata: {}, email: "reader@invalid.test" };
const profile = {
  id, email: user.email, role: "reader", is_active: true, handle: "reader-name",
  display_name: "Reader Name", invite_id: null, invited_by_user_id: null,
  profile_completed_at: "2026-01-02T00:00:00Z",
};
const result = { ok: true, role: "reader", acceptedInviteId: null, inviteConflict: false };
type Call = { url: URL; method: string; body: unknown };

function fixture(options: { rpc?: unknown; row?: unknown; user?: User | null; rpcStatus?: number } = {}) {
  const calls: Call[] = [];
  const mockFetch: typeof fetch = async (input, init) => {
    const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
    const method = init?.method ?? "GET";
    const body = typeof init?.body === "string" ? JSON.parse(init.body) : null;
    calls.push({ url, method, body });
    const isRpc = url.pathname.includes("/rpc/");
    const status = isRpc ? options.rpcStatus ?? 200 : 200;
    const payload = isRpc
      ? (status === 200 ? ("rpc" in options ? options.rpc : result) : { code: "CI_RPC_ERROR", message: "Synthetic error" })
      : ("row" in options ? options.row : profile);
    return new Response(JSON.stringify(isRpc ? payload : payload === null ? [] : [payload]),
      { status, headers: { "content-type": "application/json" } });
  };
  const client = createClient("https://example.invalid", "synthetic-ci-key", {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
    global: { fetch: mockFetch },
  });
  const actor = "user" in options ? options.user : user;
  client.auth.getUser = async () => ({ data: { user: actor ?? null }, error: null }) as Awaited<ReturnType<typeof client.auth.getUser>>;
  return { client, calls };
}

test("no verified session or mismatching expected user never calls RPC", async () => {
  const absent = fixture({ user: null });
  assert.equal((await ensureProfileForUser(absent.client)).reason, "missing_user");
  assert.equal(absent.calls.length, 0);
  const mismatch = fixture();
  assert.equal((await ensureProfileForUser(mismatch.client, otherId)).reason, "missing_user");
  assert.equal(mismatch.calls.length, 0);
});

test("identity uses only self-scoped RPC and a read of the verified user's profile", async () => {
  const { client, calls } = fixture();
  assert.deepEqual(await ensureProfileForUser(client, id), { ok: true, profile, acceptedInviteId: null, inviteConflict: false });
  assert.equal(calls.length, 2);
  assert.equal(calls[0].url.pathname, "/rest/v1/rpc/artales_ensure_profile_after_login_v082");
  assert.equal(calls[0].method, "POST");
  assert.deepEqual(calls[0].body ?? {}, {});
  assert.equal(calls[1].url.pathname, "/rest/v1/profiles");
  assert.equal(calls[1].method, "GET");
  assert.equal(calls[1].url.searchParams.get("id"), "eq." + id);
});

test("inactive, failed and unexpected RPC replies fail closed without follow-up writes or reads", async () => {
  for (const [options, reason] of [
    [{ rpc: { ok: false, reason: "inactive" } }, "inactive"],
    [{ rpcStatus: 403 }, "profile_upsert_failed"],
    [{ rpc: { ok: true, role: "admin" } }, "profile_upsert_failed"],
    [{ rpc: { ...result, role: "invalid" } }, "profile_upsert_failed"],
    [{ rpc: null }, "profile_upsert_failed"],
  ] as const) {
    const { client, calls } = fixture(options);
    assert.deepEqual(await ensureProfileForUser(client), { ok: false, reason });
    assert.equal(calls.length, 1);
  }
});

test("profile read must still match the actor and remain active", async () => {
  for (const [row, reason] of [
    [null, "profile_missing_after_upsert"],
    [{ ...profile, id: otherId }, "profile_missing_after_upsert"],
    [{ ...profile, is_active: false }, "inactive"],
    [{ ...profile, is_active: null }, "inactive"],
  ] as const) {
    const { client, calls } = fixture({ row });
    assert.deepEqual(await ensureProfileForUser(client), { ok: false, reason });
    assert.equal(calls.length, 2);
  }
});

test("onboarding sends only validated fields to one canonical RPC", async () => {
  const { client, calls } = fixture();
  const response = await completeOnboardingForUser(client, { displayName: "  Reader   Name ", handle: " Reader-Name " });
  assert.equal(response.onboardingComplete, true);
  assert.equal(calls.length, 2);
  assert.equal(calls[0].url.pathname, "/rest/v1/rpc/artales_complete_onboarding_v082");
  assert.deepEqual(calls[0].body, { display_name_input: "Reader Name", handle_input: "reader-name" });
  assert.equal(calls[1].method, "GET");
});

test("invalid onboarding, duplicate handle and missing completion marker fail safely", async () => {
  const invalid = fixture();
  assert.equal((await completeOnboardingForUser(invalid.client, { displayName: "Name", handle: "?" })).reason, "handle");
  assert.equal(invalid.calls.length, 0);
  const duplicate = fixture({ rpc: { ok: false, reason: "handle_taken" } });
  assert.equal((await completeOnboardingForUser(duplicate.client, { displayName: "Name", handle: "reader-name" })).reason, "handle_taken");
  assert.equal(duplicate.calls.length, 1);
  const incomplete = fixture({ row: { ...profile, profile_completed_at: null } });
  assert.equal((await completeOnboardingForUser(incomplete.client, { displayName: "Name", handle: "reader-name" })).reason, "profile_incomplete_after_update");
});

test("invite ambiguity is reported without changing current profile in the application", async () => {
  const { client, calls } = fixture({ rpc: { ...result, inviteConflict: true } });
  const response = await ensureProfileForUser(client);
  assert.equal(response.ok, true);
  assert.equal(response.inviteConflict, true);
  assert.equal(response.profile?.role, "reader");
  assert.equal(calls.length, 2);
});
