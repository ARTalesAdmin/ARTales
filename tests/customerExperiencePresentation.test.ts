import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { packagePresentation } from "../components/checkout/packagePresentation";

test("both storefront languages describe all packages without modifying canonical package data", () => {
  for (const code of ["credit_5","credit_10","credit_20","credit_50","support_5","support_10","support_25","support_50"]) {
    const item = { code, title: "canonical", description: "canonical", amountCents: 500 };
    const before = JSON.stringify(item);
    const cs = packagePresentation(item, "cs");
    const en = packagePresentation(item, "en");
    assert.notEqual(cs.title, "canonical");
    assert.notEqual(en.description, "canonical");
    assert.notDeepEqual(cs, en);
    assert.equal(JSON.stringify(item), before);
  }
});
test("closed commerce has shared clear notice and no public purchase CTA", () => {
  const page = readFileSync("app/credits/page.tsx", "utf8");
  assert.match(page, /MANUAL_QR_PURCHASES_OPEN \? "\/checkout\/credits" : "\/gallery"/);
  for (const path of ["app/credits/page.tsx", "app/account/credits/page.tsx", "app/checkout/credits/page.tsx", "app/checkout/support/page.tsx"]) {
    assert.match(readFileSync(path,"utf8"), /<PurchaseAvailability locale=\{locale\} open=\{MANUAL_QR_PURCHASES_OPEN\}/);
  }
});
