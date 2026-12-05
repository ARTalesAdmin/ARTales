import {createClient} from "@/lib/supabase/server";
import {createAdminClient} from "@/lib/supabase/admin";
import {getCurrentProfile} from "@/lib/auth";
import {canEditContent} from "@/lib/permissions";
import {canOpenFullReader} from "@/lib/entitlements";
import {authorizeMediaRequest,parseMediaRequest} from "@/lib/media/access";
import {createMediaAnonClient,deliverImage,mediaError} from "@/lib/media/delivery.server";
import {isDeliveredReaderImage} from "@/lib/media/readerImages.server";

export const runtime="nodejs";
export const dynamic="force-dynamic";

/** Private/editorial and Reader only. No fallback to catalogue or shared cache. */
export async function GET(req:Request) {
  const request=parseMediaRequest(new URL(req.url).searchParams);
  if (!request || request.scope==="catalogue") return mediaError(400,"media_request_invalid");
  try {
    const allowed=await authorizeMediaRequest(request,{
      isPublicCatalogueAsset:async()=>false,
      hasActiveEditorialRole:async()=>canEditContent(await getCurrentProfile()),
      findPublishedWork:async slug=>{
        const {data,error}=await createMediaAnonClient().from("works").select("id")
          .eq("slug",slug).eq("status","published").maybeSingle();
        if (error) throw Error("media_work_lookup_unavailable");
        return data?String(data.id):null;
      },
      canReadFullWork:async id=>canOpenFullReader(await getCurrentProfile(),id),
      isDeliveredReaderAsset:isDeliveredReaderImage,
    });
    if (!allowed) return mediaError(404,"media_not_found");
    const db=request.scope==="editor"?await createClient():createAdminClient();
    return await deliverImage(db,request.path,false);
  } catch {
    console.error("artales_media_delivery_failed",{scope:request.scope});
    return mediaError(503,"media_unavailable");
  }
}
