-- Local Supabase HTTP fixture. Real auth/storage schemas and operation helpers.
-- Only synthetic catalogue tables and pre-cutover policies; object bytes are seeded via Storage API.
CREATE TYPE public.app_role AS ENUM ('admin','editor','member','reader');
CREATE TABLE public.profiles (id uuid PRIMARY KEY, role public.app_role NOT NULL, is_active boolean NOT NULL);
CREATE TABLE public.works (id integer PRIMARY KEY, status text NOT NULL, cover_image_path text, content text);
CREATE TABLE public.authors (id integer PRIMARY KEY, is_public_visible boolean NOT NULL, portrait_image_path text);
CREATE TABLE public.collections (id integer PRIMARY KEY, is_public_visible boolean NOT NULL, cover_image_path text);
GRANT USAGE ON SCHEMA public,auth,storage TO anon,authenticated,service_role;
GRANT SELECT(id,role,is_active) ON public.profiles TO anon,authenticated;
GRANT SELECT(id,status,cover_image_path) ON public.works TO anon,authenticated;
GRANT SELECT(id,is_public_visible,portrait_image_path) ON public.authors TO anon,authenticated;
GRANT SELECT(id,is_public_visible,cover_image_path) ON public.collections TO anon,authenticated;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.works ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.authors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.collections ENABLE ROW LEVEL SECURITY;
CREATE POLICY profile_self ON public.profiles FOR SELECT TO authenticated USING(id=auth.uid());
CREATE POLICY works_public ON public.works FOR SELECT USING(status='published');
CREATE POLICY authors_public ON public.authors FOR SELECT USING(is_public_visible);
CREATE POLICY collections_public ON public.collections FOR SELECT USING(is_public_visible);
CREATE POLICY works_staff ON public.works FOR SELECT TO authenticated USING(EXISTS(
  SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')));
CREATE POLICY authors_staff ON public.authors FOR SELECT TO authenticated USING(EXISTS(
  SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')));
CREATE POLICY collections_staff ON public.collections FOR SELECT TO authenticated USING(EXISTS(
  SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')));
CREATE POLICY "Public can read ARTales images" ON storage.objects FOR SELECT TO anon,authenticated
  USING(bucket_id='artales-images');
CREATE POLICY "Editors can upload ARTales images" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK(bucket_id='artales-images' AND EXISTS(SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')));
CREATE POLICY "Editors can update ARTales images" ON storage.objects FOR UPDATE TO authenticated
  USING(bucket_id='artales-images' AND EXISTS(SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')))
  WITH CHECK(bucket_id='artales-images' AND EXISTS(SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')));
CREATE POLICY "Editors can delete ARTales images" ON storage.objects FOR DELETE TO authenticated
  USING(bucket_id='artales-images' AND EXISTS(SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.is_active AND p.role IN ('admin','editor')));
-- Sentinel for an unrelated private bucket; no changes to this policy.
CREATE POLICY snapshot_admin_read ON storage.objects FOR SELECT TO authenticated
  USING(bucket_id='artales-raw-snapshots' AND EXISTS(SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.is_active AND p.role='admin'));
INSERT INTO public.works VALUES
 (1,'published','works/public/cover/a.png','SYNTHETIC_PROTECTED'),
 (2,'draft','works/draft/cover/b.png','SYNTHETIC_PROTECTED'),
 (3,'archived','works/archive/cover/c.png','SYNTHETIC_PROTECTED');
INSERT INTO public.authors VALUES (1,true,'authors/public/portrait/a.png'),(2,false,'authors/hidden/portrait/b.png');
INSERT INTO public.collections VALUES (1,true,'collections/public/cover/a.png'),(2,false,'collections/hidden/cover/b.png');
