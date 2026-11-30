import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { getCurrentUser } from "@/lib/auth";

type ActivityInput = {
  actorUserId: string;
  action: string;
  targetType: string;
  targetId?: string | null;
  metadata?: Record<string, unknown>;
};

export async function recordActivity({
  actorUserId,
  action,
  targetType,
  targetId = null,
  metadata = {},
}: ActivityInput) {
  // Only trusted server actions call this after the protected operation.
  // Bind the claimed actor to the verified session, not form input or metadata.
  // Do not recheck activity here: an already committed operation still needs
  // its audit event if the account is deactivated immediately afterwards.
  const user = await getCurrentUser();
  if (!user || user.id !== actorUserId) {
    console.error("Activity log actor verification failed");
    return false;
  }

  const { error } = await createAdminClient().from("activity_log").insert({
    actor_user_id: actorUserId,
    action,
    target_type: targetType,
    target_id: targetId,
    metadata,
  });

  if (error) {
    console.error("Activity log insert failed:", error);
    return false;
  }
  return true;
}
