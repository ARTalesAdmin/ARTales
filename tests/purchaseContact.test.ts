import assert from "node:assert/strict";
import test from "node:test";
import { purchaseContactHref, PURCHASE_SUPPORT_EMAIL, withdrawalNoticeHref } from "../lib/purchaseContact";

const orderId = "8c0c6a93-34ce-4d30-9bc5-bb91505894f1";
test("order email drafts include locale and order only, no recipient override or body", () => {
  for (const locale of ["cs", "en"]) {
    const href = purchaseContactHref(orderId.toUpperCase(), locale);
    const url = new URL(href);
    assert.equal(url.protocol, "mailto:");
    assert.equal(url.pathname, PURCHASE_SUPPORT_EMAIL);
    assert.deepEqual([...url.searchParams.keys()], ["subject"]);
    assert.equal(
      url.searchParams.get("subject"),
      (locale === "cs" ? "Dotaz k objednávce ARTales" : "ARTales order enquiry") + " [" + orderId + "]",
    );
  }
});
test("malformed identity cannot inject mail headers or body", () => {
  for (const id of [null, "", {}, orderId + "\r\nBcc: other@example.com", orderId + "?body=secret"]) {
    assert.equal(purchaseContactHref(id, "cs"), "mailto:" + PURCHASE_SUPPORT_EMAIL);
  }
});

test("voluntary withdrawal template is bilingual, has no populated account data and requires sending", () => {
  for (const locale of ["cs", "en"]) {
    const url = new URL(withdrawalNoticeHref(locale));
    assert.equal(url.pathname, PURCHASE_SUPPORT_EMAIL);
    assert.deepEqual([...url.searchParams.keys()], ["subject", "body"]);
    const body = url.searchParams.get("body")!;
    assert.ok(body.startsWith(locale === "cs" ? "Oznamuji, že odstupuji" : "I hereby give notice"));
    assert.ok(body.includes(locale === "cs" ? "Účet (e-mail):\r\n" : "Account (email):\r\n"));
    assert.ok(!body.includes(orderId));
    assert.ok(!body.includes("@"));
  }
});
