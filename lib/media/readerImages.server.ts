import "server-only";
import {createAdminClient} from "@/lib/supabase/admin";
import {getCombinedContentBlocksForWorkId} from "@/lib/dbWorks";
import {sanitizeWorkBlocks} from "@/lib/blocks";
import {getStorageDeliveryPath} from "@/lib/storageImages";
import {getPreviewBlocks,projectPublicReaderBlocks} from "@/lib/workPreview";
import {verifySemanticRevision} from "@/lib/semantic/compose";
import {selectPublicSemanticDeliveryUnits,selectPublicSemanticVisuals,type PublicSemanticVisual} from "@/lib/semantic/publicDelivery";
import type {SemanticRevision} from "@/lib/semantic/model";
import {SEMANTIC_PIPELINE_ENABLED} from "@/lib/semantic/featureFlag";
import type {ReaderMediaMode} from "./access";

/** Caller has already verified publication and, for full mode, the existing
 * entitlement gate. Only images actually in the same display projection count.
 * A storage folder, candidate ID, or arbitrary manifest entry is not authority.
 * Recompute against the current published record on each image request.
 */
export async function isDeliveredReaderImage(workId:string,path:string,mode:ReaderMediaMode):Promise<boolean> {
  const db=createAdminClient();
  const preview=mode==="preview";
  if (SEMANTIC_PIPELINE_ENABLED) {
    const {data,error}=await db.from("artales_semantic_publications")
      .select("semantic_revision,visual_manifest,works!inner(status)")
      .eq("work_id",workId).eq("works.status","published").maybeSingle();
    if (error) throw Error("media_semantic_publication_unavailable");
    if (data?.semantic_revision) {
      const revision=data.semantic_revision as SemanticRevision;
      verifySemanticRevision(revision);
      const visuals=Array.isArray(data.visual_manifest)?data.visual_manifest as PublicSemanticVisual[]:[];
      return selectPublicSemanticVisuals(selectPublicSemanticDeliveryUnits(revision,preview),visuals)
        .some(v=>getStorageDeliveryPath(v.storage_path)===path);
    }
  }
  const {data,error}=await db.from("works").select("content_blocks")
    .eq("id",workId).eq("status","published").maybeSingle();
  if (error) throw Error("media_legacy_content_unavailable");
  if (!data) return false;
  const blocks=projectPublicReaderBlocks(await getCombinedContentBlocksForWorkId(
    db,workId,sanitizeWorkBlocks(data.content_blocks),true));
  const delivered=preview?getPreviewBlocks(blocks):blocks;
  return delivered.some(b=>b.type==="image" && getStorageDeliveryPath(String(b.fields?.storage_path??b.content??""))===path);
}
