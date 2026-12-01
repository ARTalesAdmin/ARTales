-- Synthetic extension to existing A2 fixture; not a replay of production.
-- Uses observed column names, existing RLS semantics and actual non-owner roles.
ALTER TABLE public.works
  ADD COLUMN title text,
  ADD COLUMN slug text,
  ADD COLUMN subtitle text,
  ADD COLUMN summary text,
  ADD COLUMN canonical_language text,
  ADD COLUMN origin_type text,
  ADD COLUMN source_label text,
  ADD COLUMN source_reference text,
  ADD COLUMN primary_author_id uuid,
  ADD COLUMN collection_id uuid,
  ADD COLUMN created_by uuid,
  ADD COLUMN updated_by uuid,
  ADD COLUMN submitted_for_review_by uuid,
  ADD COLUMN submitted_for_review_at timestamptz,
  ADD COLUMN published_by uuid,
  ADD COLUMN published_at timestamptz,
  ADD COLUMN created_at timestamptz,
  ADD COLUMN updated_at timestamptz,
  ADD COLUMN cover_image_path text,
  ADD COLUMN cover_image_alt text,
  ADD COLUMN cover_image_caption text,
  ADD COLUMN edition_title text,
  ADD COLUMN edition_version text,
  ADD COLUMN edition_language text,
  ADD COLUMN original_language text,
  ADD COLUMN edition_source_url text,
  ADD COLUMN edition_license text,
  ADD COLUMN edition_publisher text,
  ADD COLUMN publication_year text,
  ADD COLUMN isbn text,
  ADD COLUMN isbn_status text,
  ADD COLUMN edition_note_public text,
  ADD COLUMN contributor_summary text,
  ADD COLUMN title_cs text,
  ADD COLUMN title_en text,
  ADD COLUMN subtitle_cs text,
  ADD COLUMN subtitle_en text,
  ADD COLUMN summary_cs text,
  ADD COLUMN summary_en text,
  ADD COLUMN content_changed_at timestamptz,
  ADD COLUMN content_changed_by uuid,
  ADD COLUMN content text,
  ADD COLUMN content_blocks jsonb,
  ADD COLUMN cover_image_request text,
  ADD COLUMN isbn_note text,
  ADD COLUMN edition_note_internal text;
UPDATE public.works SET title=marker, slug=marker,
  content='SYNTHETIC_PROTECTED_TEXT', content_blocks='[{"content":"SYNTHETIC_PROTECTED_BLOCK"}]',
  cover_image_request='SYNTHETIC_IMAGE_REQUEST', isbn_note='SYNTHETIC_ISBN_NOTE',
  edition_note_internal='SYNTHETIC_EDITOR_NOTE';

CREATE TABLE public.work_content_block_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), work_id uuid NOT NULL REFERENCES public.works(id),
  blocks jsonb NOT NULL DEFAULT '[]', block_count int NOT NULL DEFAULT 0,
  created_by uuid, created_at timestamptz DEFAULT now(), metadata jsonb NOT NULL DEFAULT '{}'
);
ALTER TABLE public.work_content_block_batches ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.work_content_block_batches TO anon, authenticated, service_role;
CREATE POLICY "Editors can read work content block batches" ON public.work_content_block_batches
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  ));
CREATE POLICY "Editors can insert work content block batches" ON public.work_content_block_batches
  FOR INSERT TO authenticated WITH CHECK (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  ));
CREATE POLICY "Editors can update work content block batches" ON public.work_content_block_batches
  FOR UPDATE TO authenticated USING (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  )) WITH CHECK (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  ));
CREATE POLICY "Editors can delete work content block batches" ON public.work_content_block_batches
  FOR DELETE TO authenticated USING (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  ));
CREATE POLICY "Public can read published work content block batches" ON public.work_content_block_batches
  FOR SELECT TO anon,authenticated USING (
    EXISTS (SELECT 1 FROM public.works w WHERE w.id=work_content_block_batches.work_id AND w.status='published'));
INSERT INTO public.work_content_block_batches(work_id,blocks,block_count,metadata)
  SELECT id,'[{"content":"SYNTHETIC_BATCH"}]',1,'{"secret":"SYNTHETIC_CHANGESET"}' FROM public.works;

CREATE TABLE public.artales_semantic_publications (
  candidate_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), work_id uuid NOT NULL UNIQUE REFERENCES public.works(id),
  revision_sha256 text, semantic_revision jsonb, image_selection text, visual_manifest jsonb,
  published_by uuid, published_at timestamptz DEFAULT now()
);
ALTER TABLE public.artales_semantic_publications ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.artales_semantic_publications TO service_role;
GRANT SELECT ON public.artales_semantic_publications TO anon,authenticated;
CREATE POLICY "semantic_public_only_for_published_work" ON public.artales_semantic_publications
  FOR SELECT TO anon,authenticated USING (
    EXISTS (SELECT 1 FROM public.works w WHERE w.id=artales_semantic_publications.work_id AND w.status='published'));
INSERT INTO public.artales_semantic_publications(work_id,semantic_revision,visual_manifest)
  SELECT id,'{"source":{"normalized_text":"SYNTHETIC_REVISION_TAIL"}}','[]' FROM public.works;

CREATE TABLE public.artales_work_typography_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), candidate_id uuid REFERENCES public.artales_semantic_publications(candidate_id),
  term text, rule_type text, created_by uuid, created_at timestamptz DEFAULT now()
);
ALTER TABLE public.artales_work_typography_rules ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.artales_work_typography_rules TO service_role;
GRANT SELECT ON public.artales_work_typography_rules TO authenticated;
GRANT SELECT(candidate_id,term) ON public.artales_work_typography_rules TO anon;
CREATE POLICY "artales_published_work_typography_read" ON public.artales_work_typography_rules
  FOR SELECT TO anon,authenticated USING (
    EXISTS (SELECT 1 FROM public.artales_semantic_publications rel JOIN public.works w ON w.id=rel.work_id
      WHERE rel.candidate_id=artales_work_typography_rules.candidate_id AND w.status='published'));
CREATE POLICY "artales_work_rules_staff_read" ON public.artales_work_typography_rules
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.is_active IS TRUE
      AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
  ));
INSERT INTO public.artales_work_typography_rules(candidate_id,term)
  SELECT candidate_id,'SYNTHETIC_UNPUBLISHED_TERM' FROM public.artales_semantic_publications;
