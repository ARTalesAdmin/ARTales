import "server-only";
import {createClient} from "@supabase/supabase-js";
import {ARTALES_IMAGES_BUCKET,ARTALES_IMAGE_MAX_UPLOAD_BYTES} from "@/lib/storageImages";
import {imageContentType,MEDIA_NO_STORE_HEADERS,MEDIA_PUBLIC_HEADERS} from "./access";

/** A new sessionless anonymous client per request, never caller cookies. */
export function createMediaAnonClient() {
  return createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!,process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,{
    auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false},
  });
}

export function mediaError(status:number,code:string) {
  return Response.json({error:code},{status,headers:MEDIA_NO_STORE_HEADERS});
}

export async function isPublicCatalogueAsset(db:ReturnType<typeof createMediaAnonClient>,path:string):Promise<boolean> {
  const refs=await Promise.all([
    db.from("works").select("id").eq("cover_image_path",path).eq("status","published").limit(1),
    db.from("authors").select("id").eq("portrait_image_path",path).eq("is_public_visible",true).limit(1),
    db.from("collections").select("id").eq("cover_image_path",path).eq("is_public_visible",true).limit(1),
  ]);
  if (refs.some(x=>x.error)) throw Error("media_catalogue_reference_unavailable");
  return refs.some(x=>Boolean(x.data?.length));
}

/** The object has been authorized by the caller. Validate the bounded blob,
 * then return a streaming response, not the normal buffered response path.
 */
export async function deliverImage(db:ReturnType<typeof createMediaAnonClient>,path:string,publicCatalogue:boolean):Promise<Response> {
  const {data,error}=await db.storage.from(ARTALES_IMAGES_BUCKET).download(path);
  if (error || !data) return mediaError(404,"media_not_found");
  if (data.size>ARTALES_IMAGE_MAX_UPLOAD_BYTES) return mediaError(422,"media_type_or_size_invalid");
  const type=imageContentType(path,new Uint8Array(await data.arrayBuffer()));
  if (!type) return mediaError(422,"media_type_or_size_invalid");
  return new Response(data.stream(),{headers:{
    ...(publicCatalogue?MEDIA_PUBLIC_HEADERS:MEDIA_NO_STORE_HEADERS),
    "Content-Type":type,
    ...(publicCatalogue?{}:{"Cross-Origin-Resource-Policy":"same-origin"}),
  }});
}
