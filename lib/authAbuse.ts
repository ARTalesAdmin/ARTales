// Narrow validation for credential forms; never key limits on a submitted e-mail.
export const AUTH_FIELD_LIMITS={email:320,password:4096,password_confirm:4096,next:2048} as const;
export function readAuthField(form:FormData,name:keyof typeof AUTH_FIELD_LIMITS):string|null{
  const values=form.getAll(name);
  if(values.length===0)return "";
  if(values.length!==1||typeof values[0]!=="string"||values[0].length>AUTH_FIELD_LIMITS[name])return null;
  return values[0];
}
export function safeAuthNext(value:string){
  if(!value.startsWith("/")||value.startsWith("//")||/[\\\u0000-\u0020\u007f]/.test(value))return "";
  return value;
}
export function authFailure(path:string,error:"invalid_input"|"rate_limited",next=""){
  const params=new URLSearchParams({error});
  const safe=safeAuthNext(next);
  if(safe)params.set("next",safe);
  return path+"?"+params.toString();
}
