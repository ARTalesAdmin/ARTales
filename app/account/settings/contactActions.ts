"use server";
import {revalidatePath} from "next/cache";
import {redirect} from "next/navigation";
import {getCurrentProfile} from "@/lib/auth";
import {createClient} from "@/lib/supabase/server";
import {parseContactChannel} from "@/lib/contactPreference";

async function saveContact(formData:FormData, firstOnly:boolean):Promise<boolean>{
  const profile=await getCurrentProfile();
  const channel=parseContactChannel(formData.get("preferred_contact_channel"));
  if(!profile || profile.is_active!==true || !channel)return false;
  const db=await createClient();
  let query=db.from("profiles").update({preferred_contact_channel:channel})
    .eq("id",profile.id).eq("is_active",true);
  if(firstOnly)query=query.is("preferred_contact_channel",null);
  const {data,error}=await query.select("preferred_contact_channel").maybeSingle();
  if(error)return false;
  if(data?.preferred_contact_channel===channel){revalidatePath("/","layout");return true;}
  if(firstOnly&&!data){
    // A different device may have already confirmed. Preserve its choice.
    const current=await db.from("profiles").select("preferred_contact_channel").eq("id",profile.id).eq("is_active",true).maybeSingle();
    if(!current.error&&parseContactChannel(current.data?.preferred_contact_channel)){
      revalidatePath("/","layout");return true;
    }
  }
  return false;
}
export async function confirmContactPreference(_previous:{saved:boolean;failed:boolean},formData:FormData){
  try{
    const saved=await saveContact(formData,true);
    return {saved,failed:!saved};
  }catch{return {saved:false,failed:true};}
}
export async function updateContactPreference(formData:FormData):Promise<void>{
  let saved=false;
  try{saved=await saveContact(formData,false);}catch{/* confirmed write only */}
  redirect(saved?"/account/settings?success=contact":"/account/settings?error=contact");
}
