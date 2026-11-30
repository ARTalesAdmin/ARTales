import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";

const read = (file: string) => readFileSync(file, "utf8");

test("application audit writes have one server-only writer with verified session identity", () => {
  const source = read("lib/activityLog.ts");
  assert.match(source, /import "server-only"/);
  assert.match(source, /await getCurrentUser\(\)/);
  assert.match(source, /!user \|\| user.id !== actorUserId/);
  assert.ok(source.indexOf("user.id !== actorUserId") < source.indexOf('createAdminClient().from("activity_log").insert'));
  assert.match(source, /if \(error\) \{[\s\S]*return false/);
  const hits = execFileSync("git", ["grep", "-l", "-E", "activity_log", "--", "app", "lib", "components"], {encoding:"utf8"}).trim().split("\n");
  // Permit reads, but fail closed on additional direct write paths.
  for (const file of hits) {
    if (file === "lib/activityLog.ts") continue;
    const text = read(file);
    assert.doesNotMatch(text, /\.from\(\s*["']activity_log["']\s*\)\s*\.(?:insert|upsert|update|delete)\s*\(/, file);
  }
});

test("conditional or idempotent operations only log confirmed rows", () => {
  for (const [file, condition] of [
    ["app/account/community/actions.ts", "if (!removed)"],
    ["app/author/[slug]/actions.ts", "if (!removed)"],
    ["app/member/community/actions.ts", "if (!acknowledged)"],
    ["lib/actions/invites.ts", "if (error || !changed)"],
    ["lib/actions/submissions.ts", "if (error || !changed)"],
  ] as const) {
    const source = read(file);
    const lastWrite = source.lastIndexOf("await recordActivity(");
    assert.ok(source.lastIndexOf(condition) >= 0 && source.lastIndexOf(condition) < lastWrite, file);
  }
  const follow = read("app/author/[slug]/actions.ts");
  assert.match(follow, /ignoreDuplicates: true/);
  assert.match(follow, /if \(!followed\)/);
});
