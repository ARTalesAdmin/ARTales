import "server-only";
import { cache } from "react";
import { createClient } from "@/lib/supabase/server";
import { isInboxId, parseInboxUnread, parseInboxPage, parseInboxRead, type InboxCursor } from "@/lib/inboxContract";

// React render-local memo: header and sidebar share the same authenticated
// snapshot. Never cache across requests or take user identity from input.
export const getInboxUnreadCount=cache(async ():Promise<number|null>=>{
  try{
    const client=await createClient();
    const {data,error}=await client.rpc("artales_inbox_summary");
    if(error)throw new Error(error.code);
    return parseInboxUnread(data);
  }catch{
    // Do not block public navigation if the optional Inbox is unavailable.
    // null is unknown, not zero; Inbox page reports its own load error.
    return null;
  }
});
export async function readInbox(cursor:InboxCursor|null){
  const client=await createClient();
  const limit=20;
  const {data,error}=await client.rpc("artales_read_inbox",{
    p_before_at:cursor?.createdAt??null,p_before_id:cursor?.id??null,p_limit:limit,
  });
  if(error)throw new Error("Inbox unavailable");
  return parseInboxPage(data,limit);
}
export async function markInboxRead(messageId:string){
  if(!isInboxId(messageId))throw new Error("Invalid message");
  const client=await createClient();
  const {data,error}=await client.rpc("artales_mark_inbox_read",{p_message_id:messageId});
  if(error)throw new Error("Read receipt not confirmed");
  return parseInboxRead(data,messageId);
}
