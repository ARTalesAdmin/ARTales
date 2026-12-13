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
  const create = source.split("export async function createManualQrOrder(")[1]?.split("export async function ")[0];
  const pending = source.split("async function userQrPendingAction(")[1]?.split("export async function ")[0];
  for (const body of [create,pending]) {
    assert.ok(body);
    assert.match(body, /await getCurrentProfile\(\)/);
    assert.match(body, /!user \|\| !isActiveProfile\(user\)/);
    assert.ok(body.indexOf("createAdminClient()") >= 0);
    assert.ok(body.indexOf("!isActiveProfile(user)") < body.indexOf("createAdminClient()"));
    assert.match(body, /p_(?:user|actor)_id:\s*user\.id/);
  }
  assert.match(pending!, /\.rpc\("artales_manual_qr_pending_action"/);
  assert.match(create!, /\.rpc\("artales_create_manual_qr_order"/);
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

test("C1 rollout keeps new purchases and payable instructions closed without blocking order recovery", () => {
  const payments = read("lib/manualQrPayments.ts");
  assert.match(payments, /export const MANUAL_QR_PURCHASES_OPEN: boolean = false/);
  const create = payments.split("export async function createManualQrOrder(")[1]?.split("export async function ")[0];
  assert.ok(create);
  assert.match(create, /if \(!MANUAL_QR_PURCHASES_OPEN\).*purchases_closed/);
  assert.ok(create.indexOf("!MANUAL_QR_PURCHASES_OPEN") < create.indexOf("createAdminClient()"));
  assert.match(payments, /const payable = MANUAL_QR_PURCHASES_OPEN &&/);
  for (const page of ["app/checkout/credits/page.tsx", "app/checkout/support/page.tsx"]) {
    const source = read(page);
    assert.ok(source.indexOf("if (!MANUAL_QR_PURCHASES_OPEN)") >= 0);
    assert.ok(source.indexOf("if (!MANUAL_QR_PURCHASES_OPEN)") < source.indexOf("<form action="));
  }
  const qr = read("app/checkout/qr/page.tsx");
  assert.match(qr, /const canPay = MANUAL_QR_PURCHASES_OPEN && !isClosed/);
  assert.match(qr, /\{canPay \? <section className="artales-account-panel artales-qr-payment-panel">/);
  assert.match(qr, /<form action=\{cancelManualQrOrderAction\}/);
});
