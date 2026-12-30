// Match the existing beacon contract. No coercion of objects, no raw query,
// fragment, cross-site referrer path or credentials persists.
export function parseAnalyticsInput(body:Record<string,unknown>){
  if(typeof body.path!=="string"||body.path.length>500)return null;
  const path=body.path.split(/[?#]/)[0];
  if(!path.startsWith("/")||path.startsWith("//")||path.startsWith("/api/")||/[\u0000-\u001f\u007f\\]/.test(path))return null;
  const sessionId=body.sessionId==null?null:body.sessionId;
  if(sessionId!==null&&(typeof sessionId!=="string"||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(sessionId)))return null;
  let referrer:string|null=null;
  if(body.referrer!=null){
    if(typeof body.referrer!=="string"||body.referrer.length>500)return null;
    try{
      const url=new URL(body.referrer);
      if(!["https:","http:"].includes(url.protocol)||url.username||url.password)return null;
      referrer=url.origin;
    } catch {return null;}
  }
  return {path,sessionId,referrer};
}
