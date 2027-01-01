import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { getCurrentProfile, getCurrentUser } from "@/lib/auth";
import { isActiveProfile } from "@/lib/permissions";
import { abuseResponse, admissionRejection, JSON_LIMITS, takeAccountAdmission } from "@/lib/abuseGuard";
import { readBoundedJson } from "@/lib/boundedJson";
import { parseNoteInput, validNoteId, validNoteSlug } from "@/lib/readerNoteInput";

const noteJson=(payload:unknown,status=200)=>NextResponse.json(payload,{status,headers:{"Cache-Control":"private, no-store","X-Content-Type-Options":"nosniff"}});

async function authenticatedClient() {
  const supabase = await createClient();
  const user = await getCurrentUser();
  const profile = user ? await getCurrentProfile() : null;
  return { supabase, user, active: isActiveProfile(profile) };
}

export async function GET(request: NextRequest) {
  const slugs=request.nextUrl.searchParams.getAll("slug");
  const slug=slugs[0]?.trim();
  if(slugs.length!==1||!validNoteSlug(slug))return noteJson({error:"invalid_slug"},400);
  const { supabase, user, active } = await authenticatedClient();
  if (!user) return noteJson({ signedIn: false, notes: [] });
  if (!active) return noteJson({ error: "inactive" },403);
  const { data, error } = await supabase.from("reader_notes").select("*")
    .eq("user_id", user.id).eq("work_slug", slug).order("updated_at", { ascending: false });
  if (error) return noteJson({ error: "notes_unavailable" },503);
  return noteJson({ signedIn: true, notes: data });
}

export async function POST(request: NextRequest) {
  const { supabase, user, active } = await authenticatedClient();
  if (!user) return noteJson({ error: "unauthorized" },401);
  if (!active) return noteJson({ error: "inactive" },403);
  const admission=admissionRejection(takeAccountAdmission("notesAccount",user.id));
  if(admission)return abuseResponse(admission);
  const value=await readBoundedJson(request,JSON_LIMITS.notes);
  if(!value.ok)return abuseResponse(value.rejection);
  const input=parseNoteInput(value.value);
  if(!input)return noteJson({error:"invalid_note"},400);
  const row={...input,user_id:user.id};
  const { data, error } = await supabase.from("reader_notes").upsert(row, { onConflict: "id" }).select("*").single();
  if (error) return noteJson({ error: "save_failed" },503);
  return noteJson({ note: data });
}

export async function DELETE(request: NextRequest) {
  const ids=request.nextUrl.searchParams.getAll("id");
  const id=ids[0];
  if(ids.length!==1||!validNoteId(id))return noteJson({error:"invalid_id"},400);
  const { supabase, user, active } = await authenticatedClient();
  if (!user) return noteJson({ error: "unauthorized" },401);
  if (!active) return noteJson({ error: "inactive" },403);
  const admission=admissionRejection(takeAccountAdmission("notesAccount",user.id));
  if(admission)return abuseResponse(admission);
  const { error } = await supabase.from("reader_notes").delete().eq("id", id).eq("user_id", user.id);
  if (error) return noteJson({ error: "delete_failed" },503);
  return noteJson({ deleted: true });
}
