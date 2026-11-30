-- Disposable fixture extension after identity lifecycle verification. Only synthetic rows.
CREATE TYPE public.work_status AS ENUM ('draft','published');
CREATE TABLE public.works (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), status public.work_status NOT NULL DEFAULT 'draft', marker text NOT NULL DEFAULT '');
CREATE TABLE public.collections (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), is_public_visible boolean NOT NULL DEFAULT false, marker text NOT NULL DEFAULT '');
CREATE TABLE public.author_follows (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.localization_requests (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.work_feedback (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.reader_notes (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.orders (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.purchase_intents (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.reader_credit_ledger (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.reader_entitlements (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.reader_library_items (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.reader_member_unlock_ledger (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.order_items (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), order_id uuid NOT NULL REFERENCES public.orders(id), marker text NOT NULL DEFAULT '');
CREATE TABLE public.reader_entitlement_requests (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), requested_by_user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.member_submissions (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), submitted_by_user_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.artales_editorial_capabilities (profile_id uuid NOT NULL, marker text NOT NULL DEFAULT '');
CREATE TABLE public.artales_editorial_escalations (created_by uuid NOT NULL, assigned_to uuid NOT NULL, marker text NOT NULL DEFAULT '');

ALTER TABLE public.works ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.works TO anon,authenticated,service_role;
CREATE POLICY "Editors and admins can insert works" ON public.works FOR INSERT TO authenticated WITH CHECK ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role]))))));
CREATE POLICY "Editors and admins can read all works" ON public.works FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role]))))));
CREATE POLICY "Editors and admins can update works" ON public.works FOR UPDATE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role])))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role]))))));
CREATE POLICY "Public can read published works" ON public.works FOR SELECT TO public USING ((status = 'published'::public.work_status));
ALTER TABLE public.collections ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.collections TO anon,authenticated,service_role;
CREATE POLICY "Editors and admins can insert collections" ON public.collections FOR INSERT TO authenticated WITH CHECK ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role]))))));
CREATE POLICY "Editors and admins can read all collections" ON public.collections FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role]))))));
CREATE POLICY "Editors and admins can update collections" ON public.collections FOR UPDATE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role])))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.role = ANY (ARRAY['editor'::public.app_role, 'admin'::public.app_role]))))));
CREATE POLICY "Public can read visible collections" ON public.collections FOR SELECT TO public USING ((is_public_visible = true));
ALTER TABLE public.author_follows ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.author_follows TO anon,authenticated,service_role;
CREATE POLICY "Users can delete their author follows" ON public.author_follows FOR DELETE TO public USING ((auth.uid() = user_id));
CREATE POLICY "Users can insert their author follows" ON public.author_follows FOR INSERT TO public WITH CHECK ((auth.uid() = user_id));
CREATE POLICY "Users can view their author follows" ON public.author_follows FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.localization_requests ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.localization_requests TO anon,authenticated,service_role;
CREATE POLICY "Users can insert their localization requests" ON public.localization_requests FOR INSERT TO public WITH CHECK ((auth.uid() = user_id));
CREATE POLICY "Users can view their localization requests" ON public.localization_requests FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.work_feedback ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.work_feedback TO anon,authenticated,service_role;
CREATE POLICY "Users can insert their feedback" ON public.work_feedback FOR INSERT TO public WITH CHECK ((auth.uid() = user_id));
CREATE POLICY "Users can view their feedback" ON public.work_feedback FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.reader_notes ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.reader_notes TO anon,authenticated,service_role;
CREATE POLICY "reader_notes_delete_own" ON public.reader_notes FOR DELETE TO public USING ((auth.uid() = user_id));
CREATE POLICY "reader_notes_insert_own" ON public.reader_notes FOR INSERT TO public WITH CHECK ((auth.uid() = user_id));
CREATE POLICY "reader_notes_select_own" ON public.reader_notes FOR SELECT TO public USING ((auth.uid() = user_id));
CREATE POLICY "reader_notes_update_own" ON public.reader_notes FOR UPDATE TO public USING ((auth.uid() = user_id)) WITH CHECK ((auth.uid() = user_id));
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.orders TO anon,authenticated,service_role;
CREATE POLICY "users can read own orders" ON public.orders FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.order_items TO anon,authenticated,service_role;
CREATE POLICY "users can read own order items" ON public.order_items FOR SELECT TO public USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE ((o.id = order_items.order_id) AND (o.user_id = auth.uid())))));
ALTER TABLE public.purchase_intents ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.purchase_intents TO anon,authenticated,service_role;
CREATE POLICY "users can read own purchase intents" ON public.purchase_intents FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.reader_credit_ledger ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.reader_credit_ledger TO anon,authenticated,service_role;
CREATE POLICY "users can read own credit ledger" ON public.reader_credit_ledger FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.reader_entitlement_requests ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.reader_entitlement_requests TO anon,authenticated,service_role;
CREATE POLICY "requesters can read own entitlement requests" ON public.reader_entitlement_requests FOR SELECT TO public USING ((auth.uid() = requested_by_user_id));
ALTER TABLE public.reader_entitlements ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.reader_entitlements TO anon,authenticated,service_role;
CREATE POLICY "users can read own entitlements" ON public.reader_entitlements FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.reader_library_items ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.reader_library_items TO anon,authenticated,service_role;
CREATE POLICY "users can read own library items" ON public.reader_library_items FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.reader_member_unlock_ledger ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.reader_member_unlock_ledger TO anon,authenticated,service_role;
CREATE POLICY "users can read own member unlock ledger" ON public.reader_member_unlock_ledger FOR SELECT TO public USING ((auth.uid() = user_id));
ALTER TABLE public.member_submissions ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.member_submissions TO anon,authenticated,service_role;
CREATE POLICY "Editors can review submissions" ON public.member_submissions FOR UPDATE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = auth.uid()) AND (p.is_active = true) AND (p.role = ANY (ARRAY['admin'::public.app_role, 'editor'::public.app_role])))))) WITH CHECK (true);
CREATE POLICY "Internal users can create submissions" ON public.member_submissions FOR INSERT TO authenticated WITH CHECK (((submitted_by_user_id = auth.uid()) AND (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = auth.uid()) AND (p.is_active = true) AND (p.role = ANY (ARRAY['admin'::public.app_role, 'editor'::public.app_role, 'member'::public.app_role])))))));
CREATE POLICY "Members can read own submissions" ON public.member_submissions FOR SELECT TO authenticated USING (((submitted_by_user_id = auth.uid()) OR (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = auth.uid()) AND (p.is_active = true) AND (p.role = ANY (ARRAY['admin'::public.app_role, 'editor'::public.app_role])))))));
ALTER TABLE public.artales_editorial_capabilities ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.artales_editorial_capabilities TO authenticated;
GRANT ALL ON public.artales_editorial_capabilities TO service_role;
CREATE POLICY "artales_capability_owner_or_admin_read" ON public.artales_editorial_capabilities FOR SELECT TO authenticated USING (((profile_id = ( SELECT auth.uid() AS uid)) OR (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = ( SELECT auth.uid() AS uid)) AND p.is_active AND ((p.role)::text = 'admin'::text))))));
ALTER TABLE public.artales_editorial_escalations ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.artales_editorial_escalations TO authenticated;
GRANT ALL ON public.artales_editorial_escalations TO service_role;
CREATE POLICY "artales_escalations_visible_to_creator_or_admin" ON public.artales_editorial_escalations FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid) = created_by) OR (( SELECT auth.uid() AS uid) = assigned_to)));

INSERT INTO public.profiles(id,email,role,display_name,handle,is_active)
VALUES ('44444444-4444-4444-8444-444444444444','member-boundary@invalid.test','member','Member boundary','member-boundary',true);
CREATE TEMP TABLE active_boundary_actors (id uuid PRIMARY KEY);
INSERT INTO active_boundary_actors VALUES
 ('11111111-1111-4111-8111-111111111111'),
 ('22222222-2222-4222-8222-222222222222'),
 ('33333333-3333-4333-8333-333333333333'),
 ('44444444-4444-4444-8444-444444444444');
INSERT INTO public.works(status,marker) VALUES ('draft','private'),('published','public');
INSERT INTO public.collections(is_public_visible,marker) VALUES (false,'private'),(true,'public');
INSERT INTO public.author_follows(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.localization_requests(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.work_feedback(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.reader_notes(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.orders(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.purchase_intents(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.reader_credit_ledger(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.reader_entitlements(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.reader_library_items(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.reader_member_unlock_ledger(user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.order_items(order_id,marker) SELECT id,'seed' FROM public.orders;
INSERT INTO public.reader_entitlement_requests(requested_by_user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.member_submissions(submitted_by_user_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.artales_editorial_capabilities(profile_id,marker) SELECT id,'seed' FROM active_boundary_actors;
INSERT INTO public.artales_editorial_escalations(created_by,assigned_to,marker) SELECT id,id,'seed' FROM active_boundary_actors;

-- Extend the earlier synthetic identity audit table to its observed live contract.
ALTER TABLE public.activity_log ADD COLUMN id uuid PRIMARY KEY DEFAULT gen_random_uuid();
ALTER TABLE public.activity_log ADD COLUMN created_at timestamptz NOT NULL DEFAULT now();
-- NOT VALID only in this disposable fixture: some historical synthetic profiles
-- deliberately lack auth.users rows. New writes and FK actions are enforced.
ALTER TABLE public.activity_log ADD CONSTRAINT activity_log_actor_user_id_fkey
 FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL NOT VALID;
ALTER TABLE public.activity_log ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.activity_log TO anon,authenticated,service_role;
CREATE POLICY "Users can insert own activity" ON public.activity_log
 FOR INSERT TO authenticated WITH CHECK (actor_user_id=auth.uid() OR actor_user_id IS NULL);
CREATE POLICY "Users can read related activity" ON public.activity_log
 FOR SELECT TO authenticated USING (actor_user_id=auth.uid() OR EXISTS (
 SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.is_active
 AND p.role IN ('admin'::public.app_role,'editor'::public.app_role)));
