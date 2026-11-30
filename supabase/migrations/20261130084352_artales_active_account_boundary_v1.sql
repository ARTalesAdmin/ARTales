-- A2.3: refine existing account policies without changing grants or public catalogue access.
-- Source-only candidate; execute only via the governed migration path after review.

ALTER POLICY "Users can update own profile" ON public.profiles
  USING (id = (SELECT auth.uid()) AND is_active IS TRUE)
  WITH CHECK (id = (SELECT auth.uid()) AND is_active IS TRUE);

ALTER POLICY "Editors and admins can insert works" ON public.works
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "Editors and admins can read all works" ON public.works
  USING (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "Editors and admins can update works" ON public.works
  USING (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)))
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "Editors and admins can insert collections" ON public.collections
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "Editors and admins can read all collections" ON public.collections
  USING (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "Editors and admins can update collections" ON public.collections
  USING (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)))
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "Users can delete their author follows" ON public.author_follows
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Users can insert their author follows" ON public.author_follows
  WITH CHECK (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Users can view their author follows" ON public.author_follows
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Users can insert their localization requests" ON public.localization_requests
  WITH CHECK (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Users can view their localization requests" ON public.localization_requests
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Users can insert their feedback" ON public.work_feedback
  WITH CHECK (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Users can view their feedback" ON public.work_feedback
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "reader_notes_delete_own" ON public.reader_notes
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "reader_notes_insert_own" ON public.reader_notes
  WITH CHECK (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "reader_notes_select_own" ON public.reader_notes
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "reader_notes_update_own" ON public.reader_notes
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE))
  WITH CHECK (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own orders" ON public.orders
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own order items" ON public.order_items
  USING (((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE ((o.id = order_items.order_id) AND (o.user_id = auth.uid()))))) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own purchase intents" ON public.purchase_intents
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own credit ledger" ON public.reader_credit_ledger
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "requesters can read own entitlement requests" ON public.reader_entitlement_requests
  USING (((auth.uid() = requested_by_user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own entitlements" ON public.reader_entitlements
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own library items" ON public.reader_library_items
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "users can read own member unlock ledger" ON public.reader_member_unlock_ledger
  USING (((auth.uid() = user_id)) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Members can read own submissions" ON public.member_submissions
  USING ((((submitted_by_user_id = auth.uid()) OR (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = auth.uid()) AND (p.is_active = true) AND (p.role = ANY (ARRAY['admin'::public.app_role, 'editor'::public.app_role]))))))) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "Editors can review submissions" ON public.member_submissions
  USING (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)))
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE AND p.role IN ('editor'::public.app_role, 'admin'::public.app_role)));

ALTER POLICY "artales_capability_owner_or_admin_read" ON public.artales_editorial_capabilities
  USING ((((profile_id = ( SELECT auth.uid() AS uid)) OR (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = ( SELECT auth.uid() AS uid)) AND p.is_active AND ((p.role)::text = 'admin'::text)))))) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

ALTER POLICY "artales_escalations_visible_to_creator_or_admin" ON public.artales_editorial_escalations
  USING ((((( SELECT auth.uid() AS uid) = created_by) OR (( SELECT auth.uid() AS uid) = assigned_to))) AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE));

-- Audit authority cutover. Requires the compatible application release first.
-- Preserve the existing activity_log and owner-executed identity audit paths.
DROP POLICY "Users can insert own activity" ON public.activity_log;

ALTER POLICY "Users can read related activity" ON public.activity_log
  USING (
    (actor_user_id = (SELECT auth.uid()) OR EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE
        AND p.role IN ('admin'::public.app_role, 'editor'::public.app_role)
    ))
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = (SELECT auth.uid()) AND p.is_active IS TRUE
    )
  );

-- Scope the grant changes exclusively to this audit table. In particular,
-- TRUNCATE is not protected by row-level security.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON TABLE public.activity_log FROM PUBLIC, anon, authenticated, service_role;
-- A server can append the event payload, but the ID and timestamp come from
-- database defaults. No UPDATE/DELETE/TRUNCATE for the application service.
GRANT INSERT (actor_user_id, target_type, target_id, action, metadata)
  ON TABLE public.activity_log TO service_role;
-- The existing FK ON DELETE SET NULL remains intact for account deletion.
-- No data rewrite, owner change, function replacement or new public RPC.
