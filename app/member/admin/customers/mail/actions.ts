"use server";
import { redirect } from "next/navigation";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { isMailId, isMailKind } from "@/lib/transactionalMail";
import { manualMailAvailable, sendIssuedDocument } from "@/lib/transactionalMailServer";

export async function documentMailAction(form:FormData) {
  const admin=await requireAdmin();
  const id=form.get("reference"),kind=form.get("kind"),action=form.get("action");
  if(!isMailId(id)||!isMailKind(kind))redirect("/member/admin/customers/mail");
  const path="/member/admin/customers/mail?"+new URLSearchParams({reference:id,kind});
  let result="unavailable";
  if(action==="send"){
    result=await sendIssuedDocument(id,kind);
  } else if(manualMailAvailable()){
    try {
      const client=createAdminClient();
      if(action==="reserve"&&form.get("reviewed")==="yes"){
        const {data,error}=await client.rpc("artales_reserve_manual_document_mail",{
          p_actor:admin.id,p_reference:id,p_kind:kind,p_sender:form.get("sender"),p_reviewed:true,
        });
        if(!error&&data===true)result="manual_reserved";
      } else if(action==="confirm"&&form.get("sent")==="yes"){
        const {data,error}=await client.rpc("artales_confirm_manual_document_mail",{
          p_actor:admin.id,p_reference:id,p_kind:kind,p_external_ref:form.get("external_reference"),
        });
        if(!error&&data===true)result="manual_sent";
      }
    } catch { /* No external action; reload durable state. */ }
  }
  redirect(path+"&result="+encodeURIComponent(result));
}
