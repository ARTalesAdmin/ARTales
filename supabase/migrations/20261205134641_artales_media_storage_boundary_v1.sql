-- ARTales B2.3: source-only candidate, NOT a canonical production migration.
-- Requires compatible application deployment before any production change.
-- Scope: SELECT policies only. The bucket visibility is a separate supported
-- Storage operation; public URLs bypass RLS until that cutover is verified.
-- No data movement, bucket updates, new credentials, or write grants.
ALTER POLICY "Public can read ARTales images" ON storage.objects
  TO anon, authenticated
  USING (
    bucket_id = 'artales-images'
    AND storage.allow_any_operation(ARRAY['object.get_authenticated_info', 'object.get_authenticated'])
    AND (
      EXISTS (SELECT 1 FROM public.works w
        WHERE w.status = 'published' AND w.cover_image_path = objects.name)
      OR EXISTS (SELECT 1 FROM public.authors a
        WHERE a.is_public_visible IS TRUE AND a.portrait_image_path = objects.name)
      OR EXISTS (SELECT 1 FROM public.collections c
        WHERE c.is_public_visible IS TRUE AND c.cover_image_path = objects.name)
    )
  );

-- Keep the existing provider policy name: ALTER POLICY RENAME requires
-- table ownership on the actual Supabase platform, unlike updating USING.
-- The name has no effect on access control. No role/owner changes.

CREATE POLICY "Active editors can read ARTales images"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'artales-images'
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = (SELECT auth.uid())
        AND p.is_active IS TRUE
        AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
    )
  );
