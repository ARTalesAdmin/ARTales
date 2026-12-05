import {parseCatalogueMediaRequest} from "@/lib/media/access";
import {createMediaAnonClient,deliverImage,isPublicCatalogueAsset,mediaError} from "@/lib/media/delivery.server";

export const runtime="nodejs";
export const dynamic="force-dynamic";

/** Exact current public references only. Never inspect a user session. */
export async function GET(req:Request) {
  const request=parseCatalogueMediaRequest(new URL(req.url).searchParams);
  if (!request) return mediaError(400,"media_request_invalid");
  try {
    const db=createMediaAnonClient();
    if (!await isPublicCatalogueAsset(db,request.path)) return mediaError(404,"media_not_found");
    return await deliverImage(db,request.path,true);
  } catch {
    console.error("artales_media_delivery_failed",{scope:"catalogue"});
    return mediaError(503,"media_unavailable");
  }
}
