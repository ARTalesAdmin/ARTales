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
