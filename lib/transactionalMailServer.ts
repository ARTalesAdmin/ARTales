import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { requireAdmin } from "@/lib/guards";
import { dispatchMail, isMailId, isMailKind, mailEnabled, type MailKind } from "@/lib/transactionalMail";

// Called only after the canonical business operation has returned success, or
// after an explicit active-admin check. No browser-specified recipient.
function config() {
  return {VERCEL_ENV:process.env.VERCEL_ENV,ARTALES_TRANSACTIONAL_EMAIL_ENABLED:process.env.ARTALES_TRANSACTIONAL_EMAIL_ENABLED,
    RESEND_API_KEY:process.env.RESEND_API_KEY,ARTALES_RESEND_WEBHOOK_SECRET:process.env.ARTALES_RESEND_WEBHOOK_SECRET};
}
export async function sendIssuedDocument(reference: string, kind: MailKind) {
  try {
    return await dispatchMail(reference.toLowerCase(),kind,config(),{
      claim: async (id,k) => {
        const {data,error}=await createAdminClient().rpc("artales_claim_document_mail",{p_reference:id,p_kind:k});
        if(error) throw Error("claim unavailable");
        return data;
      },
      record: async (id,outcome,provider) => {
        const {data,error}=await createAdminClient().rpc("artales_record_document_mail",{
          p_attempt:id,p_outcome:outcome,p_provider:provider,
        });
        if(error) throw Error("record unavailable");
        return data;
      },
      request: fetch,
    });
  } catch { return "unavailable"; }
}
export type AdminMailRow = {
  reference:string; kind:MailKind; locale:"cs"|"en"; issued_at:string; sha256:string; recipient:string|null;
  subject:string; content:string|null; outcome:string|null; started_at:string|null; provider_id:string|null;
  recorded_at:string|null; events:{type:string;at:string}[]; manual_sender:string|null;
  reserved_at:string|null; reserved_by:string|null; sent_at:string|null; sent_by:string|null;
  external_reference:string|null; can_attempt:boolean; can_reserve:boolean;
};
export async function adminMailRows(page:number, reference?:string, kind?:MailKind):Promise<AdminMailRow[]|null> {
  const admin=await requireAdmin();
  try {
    const {data,error}=await createAdminClient().rpc("artales_admin_document_mail",{
      p_actor:admin.id,p_page:page,p_reference:reference??null,p_kind:kind??null,
    });
    if(error||!Array.isArray(data)||data.some(r=>!isMailId(r?.reference)||!isMailKind(r?.kind)||
      !Array.isArray(r?.events))) return null;
    return data;
  } catch {return null;}
}
export function automaticMailAvailable(){return mailEnabled(config());}
export function manualMailAvailable(){return process.env.VERCEL_ENV==="production";}
