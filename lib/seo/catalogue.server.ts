import "server-only";
import { createClient } from "@supabase/supabase-js";
import { CATALOGUE_SECTIONS, SITEMAP_SHARD_SIZE, SITEMAP_QUERY_SIZE, catalogueDetailPath, type CatalogueSection } from "./catalogue";

function anonymousCatalogue() {
  // Anonymous, session-independent, same public catalogue visibility as page loaders.
  return createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
    auth: { persistSession:false, autoRefreshToken:false, detectSessionInUrl:false },
    global: { fetch: (input, init) => fetch(input, { ...init, cache:"no-store" }) },
  });
}
function publicQuery(db: ReturnType<typeof anonymousCatalogue>, section: CatalogueSection, count = false) {
  const query = db.from(section).select("id,slug", count ? { head:true, count:"exact" } : {});
  return section === "works" ? query.eq("status","published") : query.eq("is_public_visible",true);
}
export async function catalogueCounts() {
  const db = anonymousCatalogue();
  const values = await Promise.all(CATALOGUE_SECTIONS.map(async section => {
    const { count,error } = await publicQuery(db,section,true);
    if (error || count === null) throw new Error("catalogue_count_unavailable");
    return [section,count] as const;
  }));
  return Object.fromEntries(values) as Record<CatalogueSection,number>;
}
export async function catalogueShard(section: CatalogueSection, page: number) {
  const db = anonymousCatalogue();
  const offset = (page-1)*SITEMAP_SHARD_SIZE;
  const paths: string[] = [];
  for (let start=offset; start<offset+SITEMAP_SHARD_SIZE; start+=SITEMAP_QUERY_SIZE) {
    const { data,error } = await publicQuery(db,section).order("id",{ascending:true})
      .range(start,start+SITEMAP_QUERY_SIZE-1);
    if (error || !data) throw new Error("catalogue_shard_unavailable");
    for (const row of data) paths.push(catalogueDetailPath(section,row.slug));
    if (data.length < SITEMAP_QUERY_SIZE) break;
  }
  return paths;
}
