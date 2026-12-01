import type { SemanticPageUnit } from "./model";

/** A heading is a single display unit, never its entire source subtree.
 * This projection is for public delivery only; QA and sealed revisions stay intact.
 */
export function projectPublicReaderUnits(units: readonly SemanticPageUnit[]): SemanticPageUnit[] {
  return units.map(unit => {
    if (unit.node.kind === "chapter" || unit.node.kind === "section") {
      return { ...unit, node: { ...unit.node, children: [] } };
    }
    return unit;
  });
}

/** Terms not present in the delivered text are not public Reader data. */
export function projectPublicReaderTerms(units: readonly SemanticPageUnit[], terms: readonly string[]): string[] {
  const normalize = (text: string) => text.replace(/\s+/gu, " ").trim().toLowerCase();
  const texts = units.flatMap(({node}) => {
    if (node.kind === "title_page") return [node.title, ...node.authors];
    if (node.kind === "chapter" || node.kind === "section") return [node.heading.raw];
    if (node.kind === "poem") return node.stanzas.flatMap(stanza => stanza.lines.map(line => line.atom.raw));
    return "atom" in node ? [node.atom.raw] : [];
  }).map(normalize);
  // Match the existing typography policy's length bounds, retaining original case.
  return terms.filter(term => {
    const value = normalize(term);
    return value.length >= 2 && value.length <= 80 && texts.some(text => text.includes(value));
  });
}

/**
 * A preview has both a unit limit (selected by the caller) and a literary
 * character budget. Stop at a whole source unit; never serialize a giant
 * paragraph/poem and rely on the client to hide its tail, or forge a shortened
 * immutable source atom. A very large first unit may yield only a title page.
 */
export const SEMANTIC_PREVIEW_MAX_CHARS = 6000;
export function limitSemanticPreviewUnits(
  units: readonly SemanticPageUnit[],
  maxChars = SEMANTIC_PREVIEW_MAX_CHARS,
): SemanticPageUnit[] {
  const selected: SemanticPageUnit[] = [];
  let remaining = maxChars;
  for (const unit of units) {
    const node = unit.node;
    if (node.kind === "title_page") continue;
    const size = node.kind === "chapter" || node.kind === "section"
      ? node.heading.raw.length
      : node.kind === "poem"
        ? node.stanzas.reduce((sum, stanza) => sum + stanza.lines.reduce((n, line) => n + line.atom.raw.length + 1, 0), 0)
        : "atom" in node ? node.atom.raw.length + (node.footnote_label?.length ?? 0) : 0;
    if (size > remaining) break;
    selected.push(unit);
    remaining -= size;
  }
  return selected;
}
