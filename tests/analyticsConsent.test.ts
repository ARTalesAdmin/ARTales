import assert from "node:assert/strict";
import test from "node:test";
import {
  ANALYTICS_CONSENT_COOKIE,
  ANALYTICS_CONSENT_GRANTED,
  ANALYTICS_CONSENT_DENIED,
  hasAnalyticsConsent,
} from "../lib/analyticsConsent";

test("analytics is disabled by default, after refusal, and for unknown consent versions", () => {
  for (const cookie of [
    "",
    "artales_locale=cs",
    `${ANALYTICS_CONSENT_COOKIE}=${ANALYTICS_CONSENT_DENIED}`,
    `${ANALYTICS_CONSENT_COOKIE}=allowed_v0`,
    `not_${ANALYTICS_CONSENT_COOKIE}=${ANALYTICS_CONSENT_GRANTED}`,
    `${ANALYTICS_CONSENT_COOKIE}=${ANALYTICS_CONSENT_GRANTED}_other`,
  ]) {
    assert.equal(hasAnalyticsConsent(cookie), false);
  }
});
test("only the exact versioned consent enables analytics", () => {
  assert.equal(
    hasAnalyticsConsent(
      `${ANALYTICS_CONSENT_COOKIE}=${ANALYTICS_CONSENT_GRANTED}`,
    ),
    true,
  );
  assert.equal(
    hasAnalyticsConsent(
      `artales_locale=cs; ${ANALYTICS_CONSENT_COOKIE}=${ANALYTICS_CONSENT_GRANTED}; other=value`,
    ),
    true,
  );
});
