import { notFound, redirect } from "next/navigation";
import ReaderClient from "@/components/reader/ReaderClient";
import {getLegacyBlockStyles} from "@/lib/rendering/legacyBlockStyles.server";
import { getCombinedContentBlocksForWorkId, getWorkBySlug } from "@/lib/dbWorks";
import { sanitizeWorkBlocks } from "@/lib/blocks";
import { getPreviewBlocks, getPreviewFallbackContent, projectPublicReaderBlocks } from "@/lib/workPreview";
import { getCurrentProfile } from "@/lib/auth";
import { canOpenFullReader } from "@/lib/entitlements";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import {createAdminClient} from "@/lib/supabase/admin";
import SemanticPublicReader from "@/components/reader/SemanticPublicReader";
import {verifySemanticRevision} from "@/lib/semantic/compose";
import type {SemanticRevision} from "@/lib/semantic/model";
import {SEMANTIC_PIPELINE_ENABLED} from "@/lib/semantic/featureFlag";

type ReaderPageProps = {
  params: Promise<{ slug: string }>;
  searchParams: Promise<{ mode?: string }>;
};

export const dynamic = "force-dynamic";

export default async function ReaderPage({
  params,
  searchParams,
}: ReaderPageProps) {
  const { slug } = await params;
  const { mode } = await searchParams;
  const work = await getWorkBySlug(slug);

  if (!work) {
    notFound();
  }

  const readerMode = mode === "full" ? "full" : "preview";
  const profile = await getCurrentProfile();
  const cookieLocale = await getCookieLocale();
  const locale = resolveProfileLocale(profile, cookieLocale);

  const canOpenFull = await canOpenFullReader(profile, work.id);

  if (readerMode === "full" && !canOpenFull) {
    const target = profile
      ? `/work/${work.slug}?access=membership_required`
      : `/login?error=register_required&next=${encodeURIComponent(`/reader/${work.slug}?mode=full`)}`;
    redirect(target);
  }

  const isPreview = readerMode === "preview";
  // This route is server-only and dynamic. The service client is never
  // exposed to the browser; it reads the published source after the gate.
  // Preview receives only its bounded display projection.
  const db=createAdminClient();
  if (SEMANTIC_PIPELINE_ENABLED) {
  const {data:semanticRelease,error:semanticError}=await db.from("artales_semantic_publications")
    .select("candidate_id,semantic_revision,visual_manifest,works!inner(status)").eq("work_id",work.id).eq("works.status","published").maybeSingle();
  if(semanticError)throw new Error("semantic_publication_registry_unavailable");
  if(semanticRelease?.semantic_revision){
    const revision=semanticRelease.semantic_revision as SemanticRevision;
    try {
      verifySemanticRevision(revision);
    } catch {
      // Never silently substitute legacy blocks for a corrupted semantic release.
      throw new Error("published_semantic_revision_invalid");
    }
    const {data:rules,error:ruleError}=await db.from("artales_work_typography_rules")
      .select("term").eq("candidate_id",semanticRelease.candidate_id);
    if(ruleError)throw new Error("published_typography_rules_unavailable");
    return <SemanticPublicReader revision={revision} title={work.title} author={work.author?.name??""}
      slug={work.slug} locale={locale} isPreview={isPreview}
      protectedTerms={(rules??[]).map(x=>x.term)}
      visuals={semanticRelease.visual_manifest??[]}/>;
  }
  }
  // Retrieve reader content only here, after the existing access decision.
  const { data: legacy, error: legacyError } = await db.from("works")
    .select("content,content_blocks").eq("id",work.id).eq("status","published").maybeSingle();
  if (legacyError) throw new Error("published_legacy_content_unavailable");
  if (!legacy) notFound();
  const combined = await getCombinedContentBlocksForWorkId(db,work.id,sanitizeWorkBlocks(legacy.content_blocks),true);
  const publicBlocks = projectPublicReaderBlocks(combined);
  const legacyStyles = await getLegacyBlockStyles();
  const blocks = isPreview ? getPreviewBlocks(publicBlocks) : publicBlocks;
  // Do not ship an unused second copy of the complete work to the client.
  // If a structured preview cannot fit, use only its public plain text.
  const fallbackContent = blocks.length > 0 ? null
    : isPreview
      ? getPreviewFallbackContent(publicBlocks.length > 0
        ? publicBlocks.filter(block=>block.type!=="image").map(block=>block.content).join("\n\n")
        : String(legacy.content ?? ""))
      : publicBlocks.length > 0 ? null : String(legacy.content ?? "");

  return (
    <ReaderClient
      slug={work.slug}
      title={work.title}
      authorName={work.author?.name ?? null}
      mode={readerMode}
      blocks={blocks}
      legacyStyles={legacyStyles}
      fallbackContent={fallbackContent}
      locale={locale}
    />
  );
}
