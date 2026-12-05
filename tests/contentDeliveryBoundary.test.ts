import { strict as assert } from "node:assert";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { composeSemanticRevision } from "../lib/semantic/compose";
import { getSemanticPageUnits } from "../lib/semantic/readerProjection";
import { limitSemanticPreviewUnits, projectPublicReaderTerms, projectPublicReaderUnits, SEMANTIC_PREVIEW_MAX_CHARS } from "../lib/semantic/publicDelivery";
import { getPreviewBlocks, projectPublicReaderBlocks } from "../lib/workPreview";
import type { WorkBlock } from "../lib/blocks";

const read = (path: string) => readFileSync(new URL("../" + path, import.meta.url), "utf8");
const sha = (s: string) => createHash("sha256").update(s).digest("hex");
const block = (type: WorkBlock["type"], content: string, fields?: WorkBlock["fields"]): WorkBlock =>
  ({ id: type, type, content, editor_note: "SYNTHETIC_INTERNAL_NOTE", fields });

test("public metadata uses an explicit projection; reader fetch follows its access decision", () => {
  const source = read("lib/dbWorks.ts");
  const detail = source.split("export async function getWorkBySlug(")[1].split("export async function getPublishedWorksByAuthorId(")[0];
  assert.doesNotMatch(detail, /\b(content|content_blocks|edition_note_internal|isbn_note|cover_image_request)\b/);
  assert.doesNotMatch(detail, /mergeAppendedBlocksForWork/);
  const route = read("app/reader/[slug]/page.tsx");
  const gate = route.indexOf('if (readerMode === "full" && !canOpenFull)');
  assert.ok(gate >= 0);
  assert.ok(route.indexOf('.from("artales_semantic_publications")') > gate);
  assert.ok(route.indexOf('.select("content,content_blocks")') > gate);
  assert.match(route, /blocks.length > 0 \? null/);
  assert.ok(route.indexOf("const db=createAdminClient()") > gate);
  assert.match(route, /works!inner\(status\)/);
  assert.match(route, /\.eq\("works.status","published"\)/);
  assert.match(source, /import "server-only"/);
  assert.match(source, /if \(!canEditContent\(profile\)\) throw/);
  const editor = source.split("export async function getWorkForEditBySlug(")[1];
  assert.ok(editor.indexOf("await assertEditorialContentRead()") < editor.indexOf("await createAdminClient()"));
  const library = read("lib/entitlements.ts");
  assert.doesNotMatch(library, /^\s+cover_image_request,\s*$/m);
});

test("public legacy display omits editorial metadata and preserves visible fields", () => {
  const rows = [
    block("paragraph", "Visible prose", { internal: "SYNTHETIC_PRIVATE_FIELD" }),
    block("letter", "Visible letter", {body:"Visible letter", place_year:"Prague", date_signature:"Yours", internal:"SYNTHETIC_PRIVATE_FIELD"}),
    block("image", "works/test/image.jpg", {storage_path:"works/test/image.jpg",caption:"Caption",alt:"Alt",alignment:"center",size:"normal",image_request:"SYNTHETIC_PRIVATE_FIELD",source_note:"SYNTHETIC_PRIVATE_FIELD"}),
  ];
  const projected = projectPublicReaderBlocks(rows);
  assert.doesNotMatch(JSON.stringify(projected), /SYNTHETIC_/);
  assert.equal(projected[0].content,"Visible prose");
  assert.equal(projected[1].fields?.place_year,"Prague");
  assert.equal(projected[2].fields?.caption,"Caption");
  assert.equal(rows[0].editor_note,"SYNTHETIC_INTERNAL_NOTE");
});

test("large structured blocks are not partially serialized to preview", () => {
  const first = block("paragraph", "Opening text.");
  const large = block("table", "Short text", {rows:[["SYNTHETIC_HIDDEN_TAIL".repeat(200)]]});
  const preview = getPreviewBlocks([first,large],100);
  assert.deepEqual(preview.map(b=>b.type),["paragraph"]);
  assert.doesNotMatch(JSON.stringify(preview),/SYNTHETIC_/);
  const small = block("table", "Short text", {rows:[["Cell A","Cell B"]]});
  assert.equal(getPreviewBlocks([small],100)[0].type,"table");
});

test("public semantic heading units do not carry the remaining source subtree", () => {
  const source = "CHAPTER I.\n\nFirst displayed paragraph.\n\n" + Array.from({length:14},(_,i)=>"Further paragraph number "+i+".").join("\n\n") + "\n\nSYNTHETIC_PREVIEW_TAIL.";
  const revision = composeSemanticRevision({work_id:"synthetic",work_slug:"synthetic",
    snapshot_ref:"sha256:"+sha("fixture"),source_bytes_sha256:sha(source),
    component_id:"epub:spine",original_byte_start:0,original_raw:source});
  const all = getSemanticPageUnits(revision);
  assert.ok(all.some(u=>u.node.kind==="chapter"||u.node.kind==="section"),"fixture needs structured heading");
  const preview = projectPublicReaderUnits(all.slice(0,12));
  assert.doesNotMatch(JSON.stringify(preview),/SYNTHETIC_PREVIEW_TAIL/);
  assert.deepEqual(projectPublicReaderTerms(preview,["First displayed paragraph","SYNTHETIC_PREVIEW_TAIL"]),["First displayed paragraph"]);
  const full = projectPublicReaderUnits(all);
  assert.match(JSON.stringify(full),/SYNTHETIC_PREVIEW_TAIL/);
  assert.deepEqual(full.map(u=>u.id),all.map(u=>u.id));
  assert.deepEqual(full.map(u=>u.source_atom_ids),all.map(u=>u.source_atom_ids));
  assert.ok(all.some(u=>(u.node.kind==="chapter"||u.node.kind==="section")&&u.node.children.length>0));
  assert.ok(full.every(u=>!(u.node.kind==="chapter"||u.node.kind==="section")||u.node.children.length===0));
  assert.match(read("components/reader/SemanticPublicReader.tsx"),/selectPublicSemanticDeliveryUnits\(revision,isPreview\)/);
  assert.match(read("lib/semantic/publicDelivery.ts"),/projectPublicReaderUnits\(isPreview\?limitSemanticPreviewUnits\(sourceUnits\.slice\(0,12\)\):sourceUnits\)/);
});

test("semantic preview does not serialize an oversized source unit or its following text", () => {
  const source = "CHAPTER I.\n\nOpening paragraph.\n\n" + "SYNTHETIC_LARGE_ATOM ".repeat(1000) + "\n\nSYNTHETIC_TAIL.";
  const revision = composeSemanticRevision({work_id:"synthetic",work_slug:"synthetic",
    snapshot_ref:"sha256:"+sha("fixture"),source_bytes_sha256:sha(source),
    component_id:"epub:spine",original_byte_start:0,original_raw:source});
  const all = getSemanticPageUnits(revision);
  const preview = projectPublicReaderUnits(limitSemanticPreviewUnits(all.slice(0,12)));
  assert.match(JSON.stringify(preview),/Opening paragraph/);
  assert.doesNotMatch(JSON.stringify(preview),/SYNTHETIC_LARGE_ATOM|SYNTHETIC_TAIL/);
  assert.ok(all.some(u=>"atom" in u.node && u.node.atom.raw.length > SEMANTIC_PREVIEW_MAX_CHARS));
  assert.equal(limitSemanticPreviewUnits(all.filter(u=>"atom" in u.node && u.node.atom.raw.length > SEMANTIC_PREVIEW_MAX_CHARS)).length,0);
  assert.match(JSON.stringify(projectPublicReaderUnits(all)),/SYNTHETIC_TAIL/);
});

test("legacy preview counts separator content and cannot exceed its budget by repeated separators", () => {
  const first = block("paragraph","Opening text.");
  const marker = block("separator","SYNTHETIC_SEPARATOR_TAIL".repeat(1000));
  const preview = getPreviewBlocks([first,marker,block("paragraph","SYNTHETIC_AFTER")],100);
  assert.deepEqual(preview.map(b=>b.type),["paragraph"]);
  assert.doesNotMatch(JSON.stringify(preview),/SYNTHETIC_/);
  const separators = Array.from({length:50},()=>block("separator","* * *"));
  const short = getPreviewBlocks([first,...separators],100);
  assert.ok(short.length<separators.length);
});
