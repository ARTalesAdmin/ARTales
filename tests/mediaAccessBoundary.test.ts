import {strict as assert} from "node:assert";
import {test} from "node:test";
import {readFileSync} from "node:fs";
import {authorizeMediaRequest,buildGuardedMediaUrl,imageContentType,isImageObjectPath,
  MEDIA_NO_STORE_HEADERS,MEDIA_PUBLIC_HEADERS,parseCatalogueMediaRequest,parseMediaRequest,type MediaAccessDependencies,type MediaRequest} from "../lib/media/access";
import {canEditContent} from "../lib/permissions";
import {selectPublicSemanticVisuals} from "../lib/semantic/publicDelivery";
import type {SemanticPageUnit} from "../lib/semantic/model";

const read=(path:string)=>readFileSync(new URL("../"+path,import.meta.url),"utf8");
const catalogue="works/book/cover/cover-a.webp";
const draft="works/draft/cover/cover-b.webp";
const previewImage="works/book/inline/early.png";
const fullImage="works/book/inline/late.png";
const otherImage="works/other/inline/late.png";
function deps(overrides:Partial<MediaAccessDependencies>={}):MediaAccessDependencies {
  return {
    isPublicCatalogueAsset:async p=>p===catalogue,
    hasActiveEditorialRole:async()=>false,
    findPublishedWork:async slug=>slug==="book"?"work-id":null,
    canReadFullWork:async()=>false,
    isDeliveredReaderAsset:async(id,p,mode)=>id==="work-id"&&(p===previewImage||(mode==="full"&&p===fullImage)),
    ...overrides,
  };
}
const reader=(path:string,mode:"preview"|"full",slug="book"):MediaRequest=>({scope:"reader",path,mode,slug});

test("strict path and scope parsing: never normalize dangerous aliases",()=>{
  for (const p of [catalogue,"works/a/cover/historical name.PNG","authors/a/portrait/x.jpg","collections/a/cover/x.jpeg"]) {
    assert.ok(isImageObjectPath(p),p);
    const url=buildGuardedMediaUrl({scope:"catalogue",path:p});
    assert.ok(url);
    assert.deepEqual(parseCatalogueMediaRequest(new URL(url,"https://example.test").searchParams),{scope:"catalogue",path:p});
    assert.match(url,/^\/api\/media\/catalogue\?/);
  }
  for(const p of ["", "https://example.test/a.png","/works/a/x.png","works//x.png","works/../x.png",
    "works/a/./x.png","works/a/%2e%2e/x.png","works/a/a%2fb.png","works/a/a\\b.png",
    "works/a/x.svg","works/a/.emptyFolderPlaceholder","works/a/x.png?download=x","works/a/x.png#x",
    "works/a/\nfile.png","artales-raw-snapshots/a/x.png","works/a/"+"a".repeat(513)+".png"]){
    assert.equal(isImageObjectPath(p),false,p);
  }
  for(const query of [
    "scope=catalogue&path="+catalogue+"&scope=editor",
    "scope=editor&path="+catalogue+"&slug=book",
    "scope=reader&path="+catalogue+"&slug=book",
    "scope=reader&path="+catalogue+"&slug=book&mode=anything",
    "scope=reader&path="+catalogue+"&slug=../book&mode=preview",
    "scope=catalogue&path=works%2Fa%2F%252e%252e%2Fx.png",
    "scope=unknown&path="+catalogue,
  ]) assert.equal(parseMediaRequest(new URLSearchParams(query)),null,query);
});

test("catalogue scope never borrows editorial authority",async()=>{
  const d=deps({hasActiveEditorialRole:async()=>{throw Error("must not check editor");}});
  assert.equal(await authorizeMediaRequest({scope:"catalogue",path:catalogue},d),true);
  assert.equal(await authorizeMediaRequest({scope:"catalogue",path:draft},d),false);
  assert.equal(await authorizeMediaRequest({scope:"catalogue",path:previewImage},d),false);
});

test("editorial image scope preserves active role boundary, not guest or member status",async()=>{
  for(const role of ["admin","editor","member","reader"]){
    for(const active of [true,false]){
      const d=deps({hasActiveEditorialRole:async()=>canEditContent({id:"synthetic",role,is_active:active})});
      assert.equal(await authorizeMediaRequest({scope:"editor",path:draft},d),
        active&&(role==="admin"||role==="editor"));
    }
  }
  assert.equal(await authorizeMediaRequest({scope:"editor",path:draft},deps()),false);
});

test("reader preview/full must reference delivered image of published work",async()=>{
  const d=deps();
  assert.equal(await authorizeMediaRequest(reader(previewImage,"preview"),d),true);
  assert.equal(await authorizeMediaRequest(reader(fullImage,"preview"),d),false);
  assert.equal(await authorizeMediaRequest(reader(otherImage,"preview"),d),false);
  assert.equal(await authorizeMediaRequest(reader(previewImage,"full"),d),false);
  const entitled=deps({canReadFullWork:async()=>true});
  assert.equal(await authorizeMediaRequest(reader(fullImage,"full"),entitled),true);
  assert.equal(await authorizeMediaRequest(reader(otherImage,"full"),entitled),false);
  assert.equal(await authorizeMediaRequest(reader(fullImage,"full","draft"),entitled),false);
});

test("no privileged reader projection when full entitlement or publication is denied",async()=>{
  let sourceReads=0;
  const d=deps({isDeliveredReaderAsset:async()=>{sourceReads++;return true;}});
  assert.equal(await authorizeMediaRequest(reader(fullImage,"full"),d),false);
  assert.equal(await authorizeMediaRequest(reader(previewImage,"preview","draft"),d),false);
  assert.equal(sourceReads,0);
  await assert.rejects(authorizeMediaRequest({scope:"catalogue",path:catalogue},
    deps({isPublicCatalogueAsset:async()=>{throw Error("db unavailable");}})),/db unavailable/);
});

test("semantic media selection uses only visible source atoms and display fields",()=>{
  const unit={source_atom_ids:["visible"]} as SemanticPageUnit;
  const visuals=[
    {anchor_atom_id:"visible",storage_path:previewImage,caption:"visible",sha256:"a",private_note:"SYNTHETIC_INTERNAL"},
    {anchor_atom_id:"hidden",storage_path:fullImage,caption:"hidden",sha256:"b",private_note:"SYNTHETIC_INTERNAL"},
  ];
  const selected=selectPublicSemanticVisuals([unit],visuals);
  assert.deepEqual(selected,[{anchor_atom_id:"visible",storage_path:previewImage,caption:"visible",sha256:"a"}]);
  assert.doesNotMatch(JSON.stringify(selected),/SYNTHETIC_INTERNAL|late\.png/);
});

test("raster type/size checks and private cache contract",()=>{
  const png=new Uint8Array([137,80,78,71,13,10,26,10,0,0,0,0]);
  const jpg=new Uint8Array([255,216,1,2,3,4,5,6,7,8,255,217]);
  const webp=new Uint8Array([82,73,70,70,0,0,0,0,87,69,66,80]);
  assert.equal(imageContentType("works/a/cover/a.png",png),"image/png");
  assert.equal(imageContentType("works/a/cover/a.jpg",jpg),"image/jpeg");
  assert.equal(imageContentType("works/a/cover/a.webp",webp),"image/webp");
  assert.equal(imageContentType("works/a/cover/a.jpg",png),null);
  assert.equal(imageContentType("works/a/cover/a.png",new Uint8Array(5*1024*1024+1)),null);
  assert.match(MEDIA_NO_STORE_HEADERS["Cache-Control"],/private.*no-store/);
  const route=read("app/api/media/image/route.ts");
  assert.match(route,/dynamic="force-dynamic"/);
  assert.ok(route.indexOf("if (!allowed)")<route.indexOf("deliverImage(db,request.path,false)"));
  assert.match(route,/request.scope==="catalogue"/);
  assert.match(route,/isPublicCatalogueAsset/);
  assert.match(route,/canOpenFullReader\(await getCurrentProfile\(\),id\)/);
  const delivery=read("lib/media/delivery.server.ts");
  assert.match(delivery,/publicCatalogue\?MEDIA_PUBLIC_HEADERS:MEDIA_NO_STORE_HEADERS/);
  assert.match(delivery,/new Response\(data.stream\(\)/);
  const readerSource=read("lib/media/readerImages.server.ts");
  assert.match(readerSource,/import "server-only"/);
  assert.match(readerSource,/verifySemanticRevision\(revision\)/);
  assert.match(readerSource,/selectPublicSemanticVisuals\(selectPublicSemanticDeliveryUnits\(revision,preview\),visuals\)/);
  assert.match(readerSource,/preview\?getPreviewBlocks\(blocks\):blocks/);
  assert.match(readerSource,/\.eq\("status","published"\)/);
  assert.match(readerSource,/getCombinedContentBlocksForWorkId/);
  const semantic=read("components/reader/SemanticPublicReader.tsx");
  assert.match(semantic,/selectPublicSemanticDeliveryUnits\(revision,isPreview\)/);
  assert.match(semantic,/selectPublicSemanticVisuals\(visibleUnits,visuals\)/);
});

test("public catalogue endpoint uses a sessionless exact reference boundary",()=>{
  assert.equal(parseCatalogueMediaRequest(new URLSearchParams({path:catalogue,scope:"editor"})),null);
  assert.equal(parseCatalogueMediaRequest(new URLSearchParams("path="+catalogue+"&path="+draft)),null);
  assert.match(MEDIA_PUBLIC_HEADERS["Cache-Control"],/public, max-age=60, s-maxage=60/);
  const route=read("app/api/media/catalogue/route.ts");
  assert.doesNotMatch(route,/getCurrentProfile|createAdminClient|supabase\/server|cookies\(/);
  assert.ok(route.indexOf("if (!await isPublicCatalogueAsset")<route.indexOf("deliverImage(db,request.path,true)"));
});

test("public image optimizer cannot resolve session-scoped media",()=>{
  const config=read("next.config.ts");
  assert.match(config,/pathname: "\/api\/media\/catalogue"/);
  assert.doesNotMatch(config,/pathname: "\/api\/media\/image|pathname: "\/\*\*|object\/public\/artales-images/);
  assert.match(config,/remotePatterns: \[\]/);
  assert.match(config,/minimumCacheTTL: 60/);
  assert.match(read("proxy.ts"),/pathname==="\/api\/media\/catalogue"\) return NextResponse.next\(\)/);
  assert.match(read("public/sw.js"),/pathname.startsWith\("\/api\/media\/"\).*pathname === "\/_next\/image"\) return;/);
  assert.match(read("components/work/WorkCoverImage.tsx"),/unoptimized=\{scope==="editor"\}/);
  assert.match(read("components/media/StorageImageDisplay.tsx"),/unoptimized=\{scope==="editor"\}/);
  assert.match(read("components/editor/WorkEditorForm.tsx"),/<WorkCoverImage\s+scope="editor"/);
  assert.match(read("components/media/EditorialImageUploadField.tsx"),/<StorageImageDisplay\s+scope="editor"/);
  assert.match(read("components/editor/WorkBlocksEditor.tsx"),/<StorageImageDisplay\s+scope="editor"/);
  assert.match(read("components/editor/CandidateCoverInput.tsx"),/getEditorStorageImageUrl\(p\)/);
  const legacy=read("components/reader/ReaderClient.tsx");
  assert.equal((legacy.match(/imageAccess=\{editorPreview\?\{scope:"editor"\}:\{scope:"reader",slug,mode\}\}/g)??[]).length,2);
  assert.match(read("components/reader/SemanticPublicReader.tsx"),/delivery_url:getReaderStorageImageUrl/);
  assert.doesNotMatch(read("lib/storageImages.ts"),/function getPublicStorageImageUrl/);
});
