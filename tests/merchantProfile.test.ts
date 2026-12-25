import { test } from "node:test";
import assert from "node:assert/strict";
import {
  activeMerchantProfile,
  activeMerchantProfileId,
  getMerchantProfile,
} from "../lib/merchantProfile";

test("the public seller is selected by an explicit version, not by the brand", () => {
  assert.equal(activeMerchantProfile.id, activeMerchantProfileId);
  assert.equal(
    getMerchantProfile(activeMerchantProfileId),
    activeMerchantProfile,
  );
  assert.equal(activeMerchantProfile.brand, "ARTales");
  assert.notEqual(activeMerchantProfile.legalName, activeMerchantProfile.brand);
  assert.match(activeMerchantProfile.registrationNumber, /^\d{8}$/);
  assert.match(activeMerchantProfile.phone, /^\+420 \d{3} \d{3} \d{3}$/);
  assert.match(activeMerchantProfile.email, /^[^\s@]+@[^\s@]+\.[^\s@]+$/);
  assert.ok(
    activeMerchantProfile.street &&
      activeMerchantProfile.postalCode &&
      activeMerchantProfile.city,
  );
});

test("original seller profile remains addressable, unknown versions never fall back", () => {
  const original = getMerchantProfile("cz-osvc-2026-v1");
  assert.equal(original.legalName, "Ivana Svobodová");
  assert.equal(original.registrationNumber, "87591626");
  assert.ok(Object.isFrozen(original));
  assert.throws(
    () => getMerchantProfile("unknown"),
    /Unknown merchant profile version/,
  );
});
