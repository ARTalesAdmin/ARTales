import test from "node:test";
import assert from "node:assert/strict";
import { caseEmail, validSender, recommendedSender } from "../lib/customerMail";

test("recommend service addresses independently of the actual sender", () => {
  for (const [category, alias] of Object.entries({
    payment: "payments",
    refund: "payments",
    technical: "support",
    account: "support",
    credit: "support",
    content: "editorial",
    other: "info",
    unknown: "info",
  }))
    assert.equal(recommendedSender(category), alias + "@artales.net");
  assert.ok(validSender("test.editor@artales.net"));
  for (const invalid of [
    "",
    "a@artales.cz",
    "a@artales.net.example",
    "a..b@artales.net",
    "a@artales.net\nbcc:x",
    "x".repeat(65) + "@artales.net",
  ])
    assert.equal(validSender(invalid), false);
});

test("compose link preserves case ID and plus address without headers or sender overrides", () => {
  const id = "c4200000-0000-4000-8000-000000000001";
  const mail = caseEmail(id, "test+case@example.org");
  const url = new URL(mail.href!);
  assert.equal(url.protocol, "mailto:");
  assert.equal(decodeURIComponent(url.pathname), "test+case@example.org");
  assert.deepEqual([...url.searchParams], [["subject", "[ARTales #" + id + "]"]]);
  assert.equal(mail.subject, url.searchParams.get("subject"));
  assert.equal(caseEmail(id, null).href, null);
  assert.equal(caseEmail(id, "a@example.org\r\nbcc:test").href, null);
});
