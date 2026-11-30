import { redirect } from "next/navigation";
import { requireAuthenticatedProfile } from "@/lib/guards";
import { isProfileComplete } from "@/lib/profileValidation";

export async function requireAccountProfile() {
  return requireAuthenticatedProfile("/login?error=register_required&next=/account");
}

export async function requireCompletedAccountProfile(next = "/account") {
  const profile = await requireAccountProfile();

  if (!isProfileComplete(profile)) {
    redirect(`/onboarding?next=${encodeURIComponent(next)}`);
  }

  return profile;
}
