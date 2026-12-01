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
