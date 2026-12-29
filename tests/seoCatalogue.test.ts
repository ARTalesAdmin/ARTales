import test from "node:test";
import assert from "node:assert/strict";
import { productionIndexing,explicitCatalogueLocale,isIndexablePath,languageUrl,alternates,localCatalogueHref,parseShard,shardCount,sitemapIndexXml,sitemapUrlsetXml,validSlug,xmlEscape } from "../lib/seo/catalogue";
import { serializeJsonLd,breadcrumb,catalogueSchema,publicImageUrl } from "../lib/seo/structured";
test("strict canonical host and positive public-route allowlist",()=>{
  assert.equal(productionIndexing("artales.net","production"),true);
  for(const [host,env] of [["artales.net","preview"],["artales.net",undefined],["preview.vercel.app","production"],["artales.net.evil.test","production"],[null,"production"]] as [string|null,string|undefined][]) assert.equal(productionIndexing(host,env),false);
  for(const p of ["/","/gallery","/work/new-book","/author/new_author","/collections/new-collection","/legal/terms"]) assert.equal(isIndexablePath(p),true,p);
  for(const p of ["/reader/new-book","/member","/account","/login","/checkout/qr","/legal/withdrawal","/api/media/image","/work/a/b","/work/../member","/dilo/old"]) assert.equal(isIndexablePath(p),false,p);
});
test("stable language urls only for real catalogue surfaces",()=>{
  assert.equal(explicitCatalogueLocale("/work/new-book",["cs"]),"cs");
  assert.equal(explicitCatalogueLocale("/member",["cs"]),null);
  for(const values of [[],["cs","en"],["cs-CZ"],["bogus"]]) assert.equal(explicitCatalogueLocale("/gallery",values),null);
  assert.deepEqual(alternates("/work/new-book"),{en:"https://artales.net/work/new-book?lang=en",cs:"https://artales.net/work/new-book?lang=cs","x-default":"https://artales.net/work/new-book?lang=en"});
  assert.equal(localCatalogueHref("/account","cs"),"/account");
  assert.throws(()=>languageUrl("/reader/new-book","en"));
  for(const bad of ["","a/b","https://evil.test","../a","x?lang=cs","a%2fb"]) assert.equal(validSlug(bad),false);
});
test("sitemap grows, stays on canonical origin, no mixed private entries",()=>{
  assert.equal(shardCount(0),0);assert.equal(shardCount(2000),1);assert.equal(shardCount(2001),2);
  assert.equal(parseShard("2.xml"),2);assert.equal(parseShard("0.xml"),null);assert.equal(parseShard("2"),null);
  const index=sitemapIndexXml({works:2001,authors:1,collections:0});
  assert.match(index,/sitemap-works-2.xml/);assert.doesNotMatch(index,/sitemap-collections-/);
  const xml=sitemapUrlsetXml(["/work/new-book","/work/new-book","/reader/new-book","/member","/legal/terms"]);
  assert.equal((xml.match(/<loc>/g)??[]).length,3);assert.match(xml,/new-book\?lang=cs/);assert.doesNotMatch(xml,/\/reader\/|\/member/);
  assert.equal(xmlEscape('<&>"\''),"&lt;&amp;&gt;&quot;&apos;");
});
test("structured data cannot break out of a script; no raw storage/private media URL",()=>{
  const entity={"@type":"Book",name:"Synthetic </script><script>attack</script> & text"};
  const schema=catalogueSchema(entity,breadcrumb("/work/new-book","Synthetic","/gallery","Gallery","en"));
  const text=serializeJsonLd(schema);
  assert.doesNotMatch(text,/<\/script>|<script>/);assert.deepEqual(JSON.parse(text),schema);
  assert.equal(publicImageUrl("https://storage.example.test/private.jpg"),undefined);
  assert.equal(publicImageUrl("/api/media/image?scope=reader"),undefined);
  assert.equal(publicImageUrl("/api/media/catalogue?path=cover.jpg"),"https://artales.net/api/media/catalogue?path=cover.jpg");
});
