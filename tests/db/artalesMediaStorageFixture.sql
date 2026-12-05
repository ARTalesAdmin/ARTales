-- Disposable PG17 synthetic fixture. No production data. RLS and restricted
-- roles model observed ACLs; Storage HTTP operation context is simulated.
CREATE ROLE anon LOGIN PASSWORD 'ci-media-only';
CREATE ROLE authenticated LOGIN PASSWORD 'ci-media-only';
CREATE ROLE service_role LOGIN PASSWORD 'ci-media-only' BYPASSRLS;
CREATE SCHEMA auth;
CREATE SCHEMA storage;
CREATE TYPE public.app_role AS ENUM ('admin','editor','member','reader');
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
-- Match the observed Storage provider helpers' operation normalization.
CREATE FUNCTION storage.operation() RETURNS text LANGUAGE sql STABLE
AS $$ SELECT current_setting('storage.operation',true) $$;
CREATE FUNCTION storage.allow_any_operation(expected_operations text[])
RETURNS boolean LANGUAGE sql STABLE AS $$
  WITH current_operation AS (SELECT storage.operation() AS raw_operation),
  normalized AS (SELECT CASE WHEN raw_operation LIKE 'storage.%'
    THEN substr(raw_operation,9) ELSE raw_operation END AS current_operation
    FROM current_operation)
  SELECT EXISTS (SELECT 1 FROM normalized n
    CROSS JOIN LATERAL unnest(expected_operations) AS expected_operation
    WHERE expected_operation IS NOT NULL AND expected_operation <> ''
      AND n.current_operation = CASE WHEN expected_operation LIKE 'storage.%'
        THEN substr(expected_operation,9) ELSE expected_operation END);
$$;
CREATE TABLE public.profiles (id uuid PRIMARY KEY, role public.app_role NOT NULL, is_active boolean NOT NULL);
CREATE TABLE public.works (id integer PRIMARY KEY, status text NOT NULL, cover_image_path text, content text);
CREATE TABLE public.authors (id integer PRIMARY KEY, is_public_visible boolean NOT NULL, portrait_image_path text);
CREATE TABLE public.collections (id integer PRIMARY KEY, is_public_visible boolean NOT NULL, cover_image_path text);
CREATE TABLE storage.buckets (id text PRIMARY KEY, public boolean NOT NULL);
CREATE TABLE storage.objects (bucket_id text REFERENCES storage.buckets(id), name text,
  metadata text, PRIMARY KEY(bucket_id,name));
GRANT USAGE ON SCHEMA public,auth,storage TO anon,authenticated,service_role;
GRANT SELECT(id,role,is_active) ON public.profiles TO anon,authenticated;
GRANT SELECT(id,status,cover_image_path) ON public.works TO anon,authenticated;
GRANT SELECT(id,is_public_visible,portrait_image_path) ON public.authors TO anon,authenticated;
GRANT SELECT(id,is_public_visible,cover_image_path) ON public.collections TO anon,authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON storage.objects TO anon,authenticated,service_role;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO service_role;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.works ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.authors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.collections ENABLE ROW LEVEL SECURITY;
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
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
INSERT INTO public.profiles VALUES
 ('11111111-1111-4111-8111-111111111111','admin',true),
 ('22222222-2222-4222-8222-222222222222','editor',true),
 ('33333333-3333-4333-8333-333333333333','reader',true),
 ('44444444-4444-4444-8444-444444444444','member',true),
 ('55555555-5555-4555-8555-555555555555','editor',false),
 ('66666666-6666-4666-8666-666666666666','admin',false);
INSERT INTO public.works VALUES
 (1,'published','works/public/cover/a.png','SYNTHETIC_PROTECTED'),
 (2,'draft','works/draft/cover/b.png','SYNTHETIC_PROTECTED'),
 (3,'archived','works/archive/cover/c.png','SYNTHETIC_PROTECTED');
INSERT INTO public.authors VALUES (1,true,'authors/public/portrait/a.png'),(2,false,'authors/hidden/portrait/b.png');
INSERT INTO public.collections VALUES (1,true,'collections/public/cover/a.png'),(2,false,'collections/hidden/cover/b.png');
INSERT INTO storage.buckets VALUES ('artales-images',true),('artales-raw-snapshots',false),('artales-source-archive',false);
INSERT INTO storage.objects VALUES
 ('artales-images','works/public/cover/a.png','public-work'),
 ('artales-images','works/draft/cover/b.png','draft-work'),
 ('artales-images','works/archive/cover/c.png','archived-work'),
 ('artales-images','authors/public/portrait/a.png','public-author'),
 ('artales-images','authors/hidden/portrait/b.png','hidden-author'),
 ('artales-images','collections/public/cover/a.png','public-collection'),
 ('artales-images','collections/hidden/cover/b.png','hidden-collection'),
 ('artales-images','works/public/inline/inside.png','inline-not-catalogue'),
 ('artales-images','works/public/cover/old.png','unreferenced-cover'),
 ('artales-raw-snapshots','works/public/cover/a.png','snapshot-same-name'),
 ('artales-source-archive','works/public/cover/a.png','archive-same-name');
