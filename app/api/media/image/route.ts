import {supabase} from "@/lib/supabase";
import {createClient} from "@/lib/supabase/server";
import {createAdminClient} from "@/lib/supabase/admin";
import {getCurrentProfile} from "@/lib/auth";
import {canEditContent} from "@/lib/permissions";
import {canOpenFullReader} from "@/lib/entitlements";
import {ARTALES_IMAGES_BUCKET,ARTALES_IMAGE_MAX_UPLOAD_BYTES} from "@/lib/storageImages";
import {authorizeMediaRequest,imageContentType,MEDIA_NO_STORE_HEADERS,parseMediaRequest} from "@/lib/media/access";
import {isDeliveredReaderImage} from "@/lib/media/readerImages.server";

export const runtime="nodejs";
export const dynamic="force-dynamic";

function errorResponse(status:number,code:string) {
  return Response.json({error:code},{status,headers:MEDIA_NO_STORE_HEADERS});
}

/** Catalogue checks use the anonymous client, not privileged metadata or
 * the current user's editorial access. Exact current reference + visibility
 * are required regardless of object path or caller's role.
 */
async function isPublicCatalogueAsset(path:string):Promise<boolean> {
  const refs=await Promise.all([
    supabase.from("works").select("id").eq("cover_image_path",path).eq("status","published").limit(1),
    supabase.from("authors").select("id").eq("portrait_image_path",path).eq("is_public_visible",true).limit(1),
    supabase.from("collections").select("id").eq("cover_image_path",path).eq("is_public_visible",true).limit(1),
  ]);
  if (refs.some(x=>x.error)) throw Error("media_catalogue_reference_unavailable");
  return refs.some(x=>Boolean(x.data?.length));
}

/** Candidate compatibility endpoint. A later reviewed cutover will tighten
 * Storage and switch every renderer to this explicit scope. While the
 * original bucket is public this route alone does not close raw access.
 */
export async function GET(req:Request) {
  const request=parseMediaRequest(new URL(req.url).searchParams);
  if (!request) return errorResponse(400,"media_request_invalid");
  try {
    const allowed=await authorizeMediaRequest(request,{
      isPublicCatalogueAsset,
      hasActiveEditorialRole:async()=>canEditContent(await getCurrentProfile()),
      findPublishedWork:async slug=>{
        const {data,error}=await supabase.from("works").select("id")
          .eq("slug",slug).eq("status","published").maybeSingle();
        if (error) throw Error("media_work_lookup_unavailable");
        return data?String(data.id):null;
      },
      canReadFullWork:async id=>canOpenFullReader(await getCurrentProfile(),id),
      isDeliveredReaderAsset:isDeliveredReaderImage,
    });
    if (!allowed) return errorResponse(404,"media_not_found");
    // Only the reader projection needs the existing server-only service
    // identity. Catalogue uses public metadata/Storage RLS; editor uses
    // its actual authenticated session and existing active-role policies.
    const db=request.scope==="catalogue"?supabase:
      request.scope==="editor"?await createClient():createAdminClient();
    const {data,error}=await db.storage.from(ARTALES_IMAGES_BUCKET).download(request.path);
    if (error || !data) return errorResponse(404,"media_not_found");
    if (data.size>ARTALES_IMAGE_MAX_UPLOAD_BYTES) return errorResponse(422,"media_type_or_size_invalid");
    const buffer=await data.arrayBuffer();
    const type=imageContentType(request.path,new Uint8Array(buffer));
    if (!type) return errorResponse(422,"media_type_or_size_invalid");
    return new Response(buffer,{headers:{
      ...MEDIA_NO_STORE_HEADERS,
      "Content-Type":type,
      "Content-Length":String(buffer.byteLength),
      ...(request.scope==="catalogue"?{}:{"Cross-Origin-Resource-Policy":"same-origin"}),
    }});
  } catch {
    // Do not log paths, source text, service credentials or session data.
    console.error("artales_media_delivery_failed",{scope:request.scope});
    return errorResponse(503,"media_unavailable");
  }
}
