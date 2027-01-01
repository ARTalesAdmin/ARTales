import "server-only";
import { headers } from "next/headers";
import { takeRequestAdmission } from "@/lib/abuseGuard";

type AuthRule="login"|"registration"|"recoveryMail"|"resetPassword"|"inviteRegistration";
export async function admitAuthAction(rule:AuthRule){
  return takeRequestAdmission(rule,await headers()).allowed;
}
