/** Public seller identity, independent of the ARTales brand and infrastructure.
 * Add a new immutable profile version and switch the active ID for a seller change.
 * Never edit a historical version to represent a different seller.
 */
export type MerchantProfile = Readonly<{
  id: string;
  brand: string;
  legalName: string;
  legalForm: "sole-trader" | "company";
  registrationNumber: string;
  street: string;
  postalCode: string;
  city: string;
  countryCode: "CZ";
  email: string;
  phone: string;
}>;

const profiles: readonly MerchantProfile[] = Object.freeze([
  Object.freeze({
    id: "cz-osvc-2026-v1",
    brand: "ARTales",
    legalName: "Ivana Svobodová",
    legalForm: "sole-trader" as const,
    registrationNumber: "87591626",
    street: "Kollárova 222/2",
    postalCode: "697 01",
    city: "Kyjov",
    countryCode: "CZ" as const,
    email: "info@artales.net",
    phone: "+420 601 586 851",
  }),
]);

export function getMerchantProfile(id: string): MerchantProfile {
  const profile = profiles.find((entry) => entry.id === id);
  if (!profile) throw new Error("Unknown merchant profile version");
  return profile;
}

export const activeMerchantProfileId = "cz-osvc-2026-v1";
export const activeMerchantProfile = getMerchantProfile(
  activeMerchantProfileId,
);
