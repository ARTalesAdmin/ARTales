import { redirect } from "next/navigation";

export const dynamic = "force-dynamic";

// A redirect is not an actual order or an affirmative analytics choice.
// Do not create a passive purchase-interest record during a GET/prefetch.
export default function CheckoutComingSoonPage() {
  redirect("/checkout/credits");
}
