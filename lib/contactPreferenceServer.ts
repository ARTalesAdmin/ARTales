import "server-only";
import {cache} from "react";
import {createClient} from "@/lib/supabase/server";
import {parseContactChannel, type ContactChannel} from "@/lib/contactPreference";

export const readContactPreference = cache(async (userId: string): Promise<{available:boolean; channel:ContactChannel|null}> => {
  const db = await createClient();
  const {data,error} = await db.from("profiles").select("preferred_contact_channel").eq("id",userId).maybeSingle();
  if (error || !data) return {available:false,channel:null};
  const channel = parseContactChannel(data.preferred_contact_channel);
  return {available:data.preferred_contact_channel===null || channel!==null,channel};
});
