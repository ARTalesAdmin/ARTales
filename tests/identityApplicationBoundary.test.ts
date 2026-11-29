import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

const read = (path: string) => readFileSync(path, "utf8");
test("all production identity adapter references are known and no service-role authority remains in the adapter", () => {
  const files = execFileSync("git", ["grep", "-l", "-E", "ensureProfileForUser|completeOnboardingForUser|artales_ensure_profile_after_login_v082|artales_complete_onboarding_v082", "--", ":(glob)**/*.ts", ":(glob)**/*.tsx", ":(glob)**/*.js", ":(glob)**/*.jsx", ":(glob)**/*.mjs", ":(glob)**/*.cjs", ":(exclude)tests/**"], { encoding: "utf8" }).trim().split("\n").sort();
  assert.deepEqual(files, [
    "app/auth/callback/route.ts", "app/login/actions.ts", "app/onboarding/actions.ts",
    "app/register/actions.ts", "lib/actions/invites.ts", "lib/profileSync.ts",
  ].sort());
  const adapter = read("lib/profileSync.ts");
  assert.doesNotMatch(adapter, /createAdminClient|\.upsert\(|\.insert\(|\.update\(|\.delete\(|\.from\("invites"\)/);
  assert.match(adapter, /client\.auth\.getUser\(\)/);
});

test("signup without session exits before identity sync and signup no longer passes invitation authority in metadata", () => {
  const invite = read("lib/actions/invites.ts").split("export async function registerFromInvite")[1];
  assert.ok(invite);
  assert.ok(invite.indexOf("if (!data.session)") >= 0);
  assert.ok(invite.indexOf("if (!data.session)") < invite.indexOf("await ensureProfileForUser("));
  assert.doesNotMatch(invite, /invited_role:\s*invite|invite_id:\s*invite|role:\s*invite/);
  const registration = read("app/register/actions.ts");
  assert.doesNotMatch(registration, /\.upsert\(|recordActivity\(/);
  assert.ok(registration.indexOf("if (data.session)") < registration.indexOf("await ensureProfileForUser("));
});
