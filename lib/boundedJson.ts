import { jsonHeaderGuard, type Rejection } from "./abuseGuard";

type JsonResult={ok:true;value:Record<string,unknown>}|{ok:false;rejection:Rejection};
const invalid=():JsonResult=>({ok:false,rejection:{status:400,code:"invalid_json"}});
const tooLarge=():JsonResult=>({ok:false,rejection:{status:413,code:"body_too_large"}});
const expired=():JsonResult=>({ok:false,rejection:{status:408,code:"body_read_timeout"}});

// Bound actual bytes, including requests without Content-Length. Do not use
// request.json()/text() first; a forged size header cannot bypass this limit.
export async function readBoundedJson(request:Request,maxBytes:number,timeoutMs=10_000):Promise<JsonResult>{
  const rejection=jsonHeaderGuard(request.headers,maxBytes);
  if(rejection)return {ok:false,rejection};
  if(!request.body)return invalid();
  const reader=request.body.getReader();
  const bytes=new Uint8Array(maxBytes);
  let length=0,complete=false;
  let timedOut=false;
  const timer=setTimeout(()=>{timedOut=true;void reader.cancel().catch(()=>undefined);},timeoutMs);
  try {
    while(true){
      const part=await reader.read();
      if(timedOut)return expired();
      if(part.done){complete=true;break;}
      if(part.value.byteLength>maxBytes-length)return tooLarge();
      bytes.set(part.value,length);length+=part.value.byteLength;
    }
    const text=new TextDecoder("utf-8",{fatal:true}).decode(bytes.subarray(0,length));
    const value:unknown=JSON.parse(text);
    if(!value||typeof value!=="object"||Array.isArray(value))return invalid();
    return {ok:true,value:value as Record<string,unknown>};
  }catch{return timedOut?expired():invalid();}
  finally{
    clearTimeout(timer);
    // Do not wait on a stalled or tee'd upload's cancellation.
    if(!complete)void reader.cancel().catch(()=>undefined);
    try{reader.releaseLock();}catch{/* pending cancellation */}
  }
}
