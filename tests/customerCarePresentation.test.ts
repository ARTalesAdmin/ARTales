import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { careEnglish, careTranslator, careDate } from "../lib/i18n/customerCare";
import { caseReplyDrafts, caseEmail } from "../lib/customerMail";

const careFiles = [
  "app/member/admin/customers/page.tsx",
  "app/member/admin/customers/cases/page.tsx",
  "app/member/admin/customers/[id]/page.tsx",
  "app/member/admin/customers/[id]/cases/[caseId]/page.tsx",
  "app/member/admin/customers/withdrawal/WithdrawalEconomics.tsx",
  "app/member/admin/customers/withdrawal/WithdrawalNotices.tsx",
  "app/member/admin/payments/page.tsx",
];

test("all explicit admin translation keys are present", () => {
  for (const file of careFiles) {
    for (const match of readFileSync(file, "utf8").matchAll(/\bt\(("(?:[^"\\]|\\.)*")\)/g)) {
      const key = JSON.parse(match[1]);
      assert.ok(Object.hasOwn(careEnglish, key), file + ": " + key);
    }
  }
  assert.equal(careTranslator("en")("Kontakt:"), "Contact:");
  assert.equal(careTranslator("cs")("Kontakt:"), "Kontakt:");
  assert.equal(careTranslator("en")("unknown_raw_value"), "unknown_raw_value");
  assert.equal(careDate(null, "en"), "—");
});

test("manual reply copy is localized, editable and does not change the correlation subject", () => {
  const cs = caseReplyDrafts("cs");
  const en = caseReplyDrafts("en");
  assert.equal(cs.length, en.length);
  assert.notDeepEqual(cs, en);
  assert.ok(cs[2].body.includes("["));
  assert.ok(en[2].body.includes("["));
  assert.equal(caseEmail("case-id", null).subject, "[ARTales #case-id]");
  assert.equal(caseEmail("case-id", null).href, null);
});
