import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  isActiveProfile, canAccessMemberZone, canEditContent, canManageInvites,
  canReviewSubmissions, getAllowedInviteRoles, canReadPreview, canReadFull,
  type ArtalesRole, type PermissionProfile,
} from "../lib/permissions";

const roles: ArtalesRole[] = ["reader", "member", "editor", "admin"];
for (const role of roles) {
  for (const active of [true, false, null, undefined]) {
    test(`permission matrix: ${role}, activity=${active}`, () => {
      const profile: PermissionProfile = { id: "synthetic", role, is_active: active };
      const staff = active === true && (role === "admin" || role === "editor");
      const internal = active === true && role !== "reader";
      assert.equal(isActiveProfile(profile), active === true);
      assert.equal(canAccessMemberZone(profile), internal);
      assert.equal(canEditContent(profile), staff);
      assert.equal(canManageInvites(profile), staff);
      assert.equal(canReviewSubmissions(profile), staff);
      assert.deepEqual(getAllowedInviteRoles(profile), !staff ? [] :
        role === "admin" ? ["editor", "member", "reader"] : ["member", "reader"]);
      assert.equal(canReadFull(profile), active === true);
      assert.equal(canReadPreview(), true);
    });
  }
}
test("missing identity and unknown role never acquire staff authority", () => {
  for (const profile of [null, undefined, {id: "synthetic", role: "unknown", is_active: true}]) {
    assert.equal(canAccessMemberZone(profile), false);
    assert.equal(canEditContent(profile), false);
    assert.equal(canManageInvites(profile), false);
    assert.equal(canReviewSubmissions(profile), false);
  }
  assert.equal(isActiveProfile(null), false);
  assert.equal(canReadFull(undefined), false);
});

const read = (file: string) => readFileSync(file, "utf8");
// Source contracts are deliberate regression tripwires, not HTTP/browser tests.
test("account mutations retain the active profile guard before privileged work", () => {
  for (const file of [
    "app/account/profile/actions.ts", "app/account/settings/actions.ts",
    "app/account/community/actions.ts", "app/author/[slug]/actions.ts",
    "app/work/[slug]/actions.ts", "app/account/security/actions.ts",
  ]) {
    const source = read(file);
    const sections = source.split(/export async function /).slice(1);
    assert.ok(sections.length, file);
    for (const body of sections) {
      assert.match(body, /await requireAuthenticatedProfile\(/, file);
      const guard = body.indexOf("await requireAuthenticatedProfile(");
      const service = body.indexOf("createAdminClient()");
      assert.ok(service < 0 || guard < service, file);
    }
  }
});
test("payment service entry points retain active identity before service access", () => {
  const source = read("lib/manualQrPayments.ts");
  // QR checkout now uses an owned, reviewed offer, not the removed direct
  // order creator. Keep the identity fence on every replacement entry point.
  const pending = source.split("async function userQrPendingAction(")[1]?.split("export async function ")[0];
  assert.ok(pending);
  assert.match(pending, /await getCurrentProfile\(\)/);
  assert.match(pending, /!user \|\| !isActiveProfile\(user\)/);
  assert.ok(pending.indexOf("createAdminClient()") >= 0);
  assert.ok(pending.indexOf("!isActiveProfile(user)") < pending.indexOf("createAdminClient()"));
  assert.match(pending, /p_actor_id:\s*user\.id/);
  assert.match(pending, /\.rpc\("artales_manual_qr_pending_action"/);
  assert.doesNotMatch(source,/artales_create_manual_qr_order|export async function createManualQrOrder/);
  const checkout=read("lib/qrContractCheckoutServer.ts");
  assert.match(checkout,/import "server-only"/);
  const account=checkout.split("async function activeAccount(")[1]?.split("async function readForActor(")[0];
  const ownRead=checkout.split("async function readForActor(")[1]?.split("export async function ")[0];
  assert.ok(account && ownRead);
  assert.match(account,/await getCurrentProfile\(\)/);
  assert.match(account,/profile && isActiveProfile\(profile\) && isProfileComplete\(profile\)\?profile:null/);
  assert.doesNotMatch(account,/createAdminClient\(/);
  assert.match(ownRead,/\.rpc\("artales_read_own_qr_contract_review"/);
  assert.match(ownRead,/p_user_id:actorId/);
  assert.doesNotMatch(checkout,/export async function (activeAccount|readForActor)/);
  for (const [name,rpc] of [["prepareQrContractReview","artales_prepare_qr_contract_review"],
      ["confirmQrContractReview","artales_confirm_qr_contract_review"]] as const) {
    const body=checkout.split("export async function "+name+"(")[1]?.split("export async function ")[0];
    assert.ok(body,name);
    assert.match(body,/const actor=await activeAccount\(\);/);
    assert.match(body,/if \(!actor\) return \{ok:false,reason:"not_authenticated"\}/);
    assert.match(body,/p_user_id:actor\.id/);
    assert.ok(body.includes('.rpc("'+rpc+'"'),name);
    assert.ok(body.indexOf("if (!actor)")<body.indexOf("createAdminClient()"),name);
    if (name==="confirmQrContractReview") {
      assert.match(body,/await readForActor\(actor\.id,input\.reviewId\)/);
      assert.ok(body.indexOf("if (!actor)")<body.indexOf("await readForActor"),name);
    }
  }
  const readReview=checkout.split("export async function readQrContractReview(")[1]?.split("export async function ")[0];
  assert.ok(readReview);
  assert.match(readReview,/const actor=await activeAccount\(\);/);
  assert.match(readReview,/return actor\?readForActor\(actor\.id,reviewId\):\{ok:false,reason:"not_authenticated"\}/);
  const acknowledgement=read("lib/qrOrderAcknowledgementServer.ts");
  assert.match(acknowledgement,/import "server-only"/);
  assert.match(acknowledgement,/const actor=await getCurrentProfile\(\)/);
  assert.match(acknowledgement,/if \(!actor\) return \{ok:false,reason:"not_authenticated"\}/);
  assert.match(acknowledgement,/if \(!isActiveProfile\(actor\)\) return \{ok:false,reason:"inactive_account"\}/);
  assert.ok(acknowledgement.indexOf("if (!isActiveProfile(actor))")<acknowledgement.indexOf("createAdminClient()"));
  assert.match(acknowledgement,/\.rpc\("artales_read_own_qr_contract_evidence"/);
  assert.match(acknowledgement,/p_user_id:actor\.id/);
  const documents=read("lib/qrOrderDocumentsServer.ts");
  assert.match(documents,/import "server-only"/);
  assert.match(documents,/const actor=await getCurrentProfile\(\)/);
  assert.match(documents,/if\(!actor\)return \{ok:false,reason:"not_authenticated"\}/);
  assert.match(documents,/if\(!isActiveProfile\(actor\)\)return \{ok:false,reason:"inactive_account"\}/);
  assert.ok(documents.indexOf("if(!isActiveProfile(actor))")<documents.indexOf("createAdminClient()"));
  assert.match(documents,/p_user_id:actor\.id,p_order_id:canonicalOrderId/);
  assert.doesNotMatch(documents,/export async function readOwnQrDocument/);
  const report=source.split("export async function reportManualQrPaymentSent(")[1]?.split("export async function ")[0];
  const cancel=source.split("export async function cancelManualQrOrderForUser(")[1]?.split("export async function ")[0];
  assert.ok(report && cancel);
  assert.match(report, /return userQrPendingAction\(orderId,"user_report"\)/);
  assert.match(cancel, /return userQrPendingAction\(orderId,"user_cancel"\)/);
  assert.doesNotMatch(report+cancel,/createAdminClient\(\)/);
});
test("notes and QR handlers retain account checks; signout and public locale remain available", () => {
  const notes = read("app/api/reader/notes/route.ts");
  for (const method of ["GET", "POST", "DELETE"]) {
    const body = notes.split(`export async function ${method}(`)[1]?.split("export async function ")[0];
    assert.ok(body, method);
    assert.match(body, /if \(!active\).*403/);
  }
  const qr = read("app/api/payments/qr/[orderId]/route.ts");
  assert.ok(qr.indexOf("!isActiveProfile(user)") >= 0);
  assert.ok(qr.indexOf("getManualQrOrderSummary(user.id,orderId)") >= 0);
  assert.ok(qr.indexOf("!isActiveProfile(user)") < qr.indexOf("getManualQrOrderSummary(user.id,orderId)"));
  assert.doesNotMatch(qr,/createAdminClient\(\)/);
  const summary=read("lib/manualQrPayments.ts").split("export async function getManualQrOrderSummary(")[1]?.split("async function userQrPendingAction(")[0];
  assert.ok(summary);
  assert.match(summary,/\.eq\("user_id", userId\)/);
  assert.match(summary,/\.eq\("provider", "manual_qr"\)/);
  const locale = read("lib/i18n/actions.ts");
  assert.match(locale, /if \(profile && isActiveProfile\(profile\)\)/);
  assert.ok(locale.indexOf("cookieStore.set(") < locale.indexOf("if (profile && isActiveProfile(profile))"));
  const logout = read("app/member/actions.ts").split("export async function logout(")[1];
  assert.ok(logout);
  assert.match(logout, /auth\.signOut\(/);
  assert.doesNotMatch(logout, /requireMemberZoneAccess\(/);
});
