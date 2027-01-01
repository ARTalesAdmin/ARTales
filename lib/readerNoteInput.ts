import { readerNoteColors } from "./reader/readerStorage";

const layouts=new Set(["pagedFlow","spread","scroll","page"]);
export function validNoteId(value:unknown):value is string{
  return typeof value==="string"&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
}
export function validNoteSlug(value:unknown):value is string{
  return typeof value==="string"&&value.length>0&&value.length<=240&&value.trim()===value&&!/[\u0000-\u001f\u007f]/.test(value);
}
const finite=(v:unknown,base:number)=>v==null?base:typeof v==="number"&&Number.isFinite(v)?v:null;
const integer=(v:unknown)=>typeof v==="number"&&Number.isInteger(v)&&v>=0&&v<=2147483647?v:null;
function timestamp(v:unknown,now:string){
  return v==null?now:typeof v==="string"&&v.length<=64&&Number.isFinite(Date.parse(v))?v:null;
}
export function parseNoteInput(value:Record<string,unknown>,now=new Date().toISOString()){
  if(!validNoteId(value.id)||!validNoteSlug(value.slug))return null;
  const progress=finite(value.progressPercent,0),scroll=finite(value.scrollY,0);
  const created=timestamp(value.createdAt,now),updated=timestamp(value.updatedAt,now);
  if(progress===null||progress<0||progress>100||scroll===null||!created||!updated)return null;
  return {
    id:value.id,work_slug:value.slug,
    title:typeof value.title==="string"?value.title.slice(0,160)||null:null,
    body:typeof value.body==="string"?value.body.slice(0,4000)||null:null,
    color:readerNoteColors.find(c=>c===value.color)??"gold",
    progress_percent:progress,scroll_y:scroll,
    page_index:integer(value.pageIndex),page_count:integer(value.pageCount),
    layout_mode:typeof value.layoutMode==="string"&&layouts.has(value.layoutMode)?value.layoutMode:null,
    created_at:created,updated_at:updated
  };
}
