-- ARTales B1/B2: separate public catalogue access from full reader delivery.
-- Requires the guarded application deployment before production APPLY.
-- No data movement, new content storage, new entitlement rule or staff write grant.
-- RLS still controls row visibility; column grants prevent reading raw content
-- through the public and shared authenticated database roles.
REVOKE SELECT ON TABLE public.works FROM PUBLIC, anon, authenticated;
REVOKE SELECT (content, content_blocks, cover_image_request, isbn_note, edition_note_internal)
  ON TABLE public.works FROM PUBLIC, anon, authenticated;
GRANT SELECT (
  id, title, slug, subtitle, summary, canonical_language, origin_type, source_label, source_reference, status, primary_author_id, collection_id,
  created_by, updated_by, submitted_for_review_by, submitted_for_review_at, published_by, published_at, created_at, updated_at,
  cover_image_path, cover_image_alt, cover_image_caption, edition_title, edition_version, edition_language, original_language, edition_source_url, edition_license,
  edition_publisher, publication_year, isbn, isbn_status, edition_note_public, contributor_summary,
  title_cs, title_en, subtitle_cs, subtitle_en, summary_cs, summary_en, content_changed_at, content_changed_by
) ON TABLE public.works TO anon, authenticated;

-- Preserve active editor/admin policies and the existing scoped writes.
DROP POLICY "Public can read published work content block batches" ON public.work_content_block_batches;
REVOKE SELECT ON TABLE public.work_content_block_batches FROM PUBLIC, anon;
REVOKE SELECT (id, work_id, blocks, block_count, created_by, created_at, metadata)
  ON TABLE public.work_content_block_batches FROM PUBLIC, anon;

-- Published revision is not the public display projection: it includes the
-- archived source and editor evidence. Staff retain the existing published-row
-- restriction; the server delivers only authorized display units to readers.
ALTER POLICY "semantic_public_only_for_published_work"
  ON public.artales_semantic_publications TO authenticated
  USING (
    EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  )
    AND EXISTS (SELECT 1 FROM public.works w
      WHERE w.id = artales_semantic_publications.work_id
        AND w.status = 'published'::public.work_status)
  );
ALTER POLICY "semantic_public_only_for_published_work"
  ON public.artales_semantic_publications RENAME TO "semantic_staff_only_for_published_work";
REVOKE SELECT ON TABLE public.artales_semantic_publications FROM PUBLIC, anon;
REVOKE SELECT (candidate_id, work_id, revision_sha256, semantic_revision, image_selection, visual_manifest, published_by, published_at)
  ON TABLE public.artales_semantic_publications FROM PUBLIC, anon;

-- Typography terms can reveal text outside the preview; serve only relevant
-- terms via the already guarded reader. Keep existing active-staff policy.
DROP POLICY "artales_published_work_typography_read" ON public.artales_work_typography_rules;
REVOKE SELECT ON TABLE public.artales_work_typography_rules FROM PUBLIC, anon;
REVOKE SELECT (id, candidate_id, term, rule_type, created_by, created_at)
  ON TABLE public.artales_work_typography_rules FROM PUBLIC, anon;
