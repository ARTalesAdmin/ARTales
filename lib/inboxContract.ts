// Pure Inbox response contract. Unknown data never becomes a false zero.
const categories=["welcome","information","transaction","action_required","support","reward","system"] as const;
type Category=typeof categories[number];
const destinations=["library","gallery","credits","membership","reconciliation"] as const;
type Destination=typeof destinations[number];
export type InboxMessage={
  id:string; category:Category; subjectCs:string; subjectEn:string; bodyCs:string; bodyEn:string;
  createdAt:string; readAt:string|null; actionRequired:boolean; destination:Destination|null; qrOrderId:string|null;
};
export type InboxCursor={createdAt:string;id:string};
function object(value:unknown):Record<string,unknown>{
  if(!value||typeof value!=="object"||Array.isArray(value))throw new Error("Invalid Inbox result");
  return value as Record<string,unknown>;
}
export function isInboxId(value:unknown):value is string{
  return typeof value==="string"&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
}
function timestamp(value:unknown):value is string{
  return typeof value==="string"&&value.length<=64&&/^\d{4}-\d{2}-\d{2}T/.test(value)&&Number.isFinite(Date.parse(value));
}
function text(value:unknown,max:number):string{
  if(typeof value!=="string"||!value.trim()||value.length>max)throw new Error("Invalid Inbox text");
  return value;
}
export function parseInboxCursor(at:unknown,id:unknown):InboxCursor|null{
  return timestamp(at)&&isInboxId(id)?{createdAt:at,id}:null;
}
export function parseInboxUnread(value:unknown):number{
  const result=object(value);
  if(result.ok!==true||typeof result.unread!=="string"||!/^\d+$/.test(result.unread))throw new Error("Inbox count unavailable");
  const count=Number(result.unread);
  if(!Number.isSafeInteger(count)||count<0)throw new Error("Invalid Inbox count");
  return count;
}
export function parseInboxPage(value:unknown,limit:number){
  const result=object(value);
  if(result.ok!==true||!Array.isArray(result.messages)||result.messages.length>limit||typeof result.has_more!=="boolean"
    ||(result.has_more&&result.messages.length!==limit))throw new Error("Inbox unavailable");
  const messages:InboxMessage[]=result.messages.map((value:unknown)=>{
    const m=object(value);
    if(!isInboxId(m.id)||!categories.includes(m.category as Category)||!timestamp(m.created_at)
      ||(m.read_at!==null&&!timestamp(m.read_at))||typeof m.action_required!=="boolean"
      ||(m.destination!==null&&!destinations.includes(m.destination as Destination)))throw new Error("Invalid Inbox message");
    const qrOrderId=m.qr_order_id??null;
    if(qrOrderId!==null&&(!isInboxId(qrOrderId)||m.category!=="transaction"||m.destination!==null||m.action_required))
      throw new Error("Invalid Inbox order link");
    return {id:m.id,category:m.category as Category,subjectCs:text(m.subject_cs,200),subjectEn:text(m.subject_en,200),
      bodyCs:text(m.body_cs,6000),bodyEn:text(m.body_en,6000),createdAt:m.created_at,readAt:m.read_at as string|null,
      actionRequired:m.action_required,destination:m.destination as Destination|null,qrOrderId};
  });
  if(new Set(messages.map(m=>m.id)).size!==messages.length)throw new Error("Duplicate Inbox message");
  const last=messages.at(-1);
  return {messages,next:result.has_more&&last?{createdAt:last.createdAt,id:last.id}:null};
}
export function parseInboxRead(value:unknown,messageId:string){
  const r=object(value);
  if(r.ok!==true||r.message_id!==messageId||!timestamp(r.read_at))throw new Error("Read receipt not confirmed");
  return r.read_at;
}
