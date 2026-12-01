import { getTableBlockPlainText, normalizeTableBlockFields, type WorkBlock } from "@/lib/blocks"

const DEFAULT_PREVIEW_CHAR_LIMIT = 2000
const PREVIEW_OVERFLOW_CHAR_LIMIT = 500
const MIN_USEFUL_SENTENCE_LENGTH = 280

/** Keep only fields consumed by the public display; do not serialize editorial notes. */
export function projectPublicReaderBlocks(blocks: readonly WorkBlock[]): WorkBlock[] {
  return blocks.map(block => {
    const base: WorkBlock = { id: block.id, type: block.type, content: block.content, editor_note: null }
    if (block.type === "letter") {
      const body = String(block.fields?.body ?? block.content ?? "")
      return { ...base, content: body, fields: {
        body,
        place_year: String(block.fields?.place_year ?? ""),
        date_signature: String(block.fields?.date_signature ?? ""),
      } }
    }
    if (block.type === "image") {
      const storage_path = String(block.fields?.storage_path ?? block.content ?? "")
      return { ...base, content: storage_path, fields: {
        storage_path,
        caption: String(block.fields?.caption ?? ""),
        alt: String(block.fields?.alt ?? ""),
        alignment: String(block.fields?.alignment ?? "center"),
        size: String(block.fields?.size ?? "normal"),
      } }
    }
    if (block.type === "table") {
      const fields = normalizeTableBlockFields(block.fields)
      // Hidden column headers are not part of the display payload.
      if (fields.show_column_headers === false) delete fields.headers
      return { ...base, content: getTableBlockPlainText(fields), fields }
    }
    return base
  })
}

function getBlockText(block: WorkBlock): string {
  if (block.type === "letter") {
    return String(block.fields?.body ?? block.content ?? "").trim()
  }

  return String(block.content ?? "").trim()
}

function hasReadableText(block: WorkBlock): boolean {
  if (block.type === "separator") return true
  return getBlockText(block) !== ""
}

function getLastSentenceBoundary(text: string): number {
  const sentenceBoundaryPattern = /[.!?…](?=\s|$)/g
  let match: RegExpExecArray | null
  let lastBoundary = -1

  while ((match = sentenceBoundaryPattern.exec(text)) !== null) {
    lastBoundary = match.index + match[0].length
  }

  return lastBoundary
}

function getFirstSentenceBoundaryAfter(text: string, minIndex: number): number {
  const sentenceBoundaryPattern = /[.!?…](?=\s|$)/g
  let match: RegExpExecArray | null

  while ((match = sentenceBoundaryPattern.exec(text)) !== null) {
    const boundary = match.index + match[0].length
    if (boundary >= minIndex) return boundary
  }

  return -1
}

function trimToWordBoundary(text: string): string {
  const trimmed = text.trim()
  const lastWhitespaceIndex = trimmed.search(/\s+\S*$/)

  if (lastWhitespaceIndex > MIN_USEFUL_SENTENCE_LENGTH) {
    return trimmed.slice(0, lastWhitespaceIndex).trim()
  }

  return trimmed
}

export function truncateTextForPreview(
  text: string,
  preferredCharLimit = DEFAULT_PREVIEW_CHAR_LIMIT
): string {
  const normalized = text.replace(/\r\n/g, "\n").trim()

  if (normalized.length <= preferredCharLimit) return normalized

  const hardLimit = Math.min(
    normalized.length,
    preferredCharLimit + PREVIEW_OVERFLOW_CHAR_LIMIT
  )
  const candidate = normalized.slice(0, hardLimit)
  const lastBoundaryBeforeLimit = getLastSentenceBoundary(
    candidate.slice(0, preferredCharLimit)
  )

  if (lastBoundaryBeforeLimit >= MIN_USEFUL_SENTENCE_LENGTH) {
    return candidate.slice(0, lastBoundaryBeforeLimit).trim()
  }

  const firstBoundaryAfterLimit = getFirstSentenceBoundaryAfter(
    candidate,
    preferredCharLimit
  )

  if (firstBoundaryAfterLimit >= MIN_USEFUL_SENTENCE_LENGTH) {
    return candidate.slice(0, firstBoundaryAfterLimit).trim()
  }

  return `${trimToWordBoundary(normalized.slice(0, preferredCharLimit))}…`
}

function cloneBlockWithText(block: WorkBlock, nextText: string): WorkBlock {
  if (block.type === "letter") {
    return {
      ...block,
      content: nextText,
      fields: {
        ...(block.fields ?? {}),
        body: nextText,
      },
    }
  }

  return {
    ...block,
    content: nextText,
  }
}

export function getPreviewBlocks(
  blocks: WorkBlock[],
  preferredCharLimit = DEFAULT_PREVIEW_CHAR_LIMIT
): WorkBlock[] {
  const visibleBlocks = projectPublicReaderBlocks(blocks).filter(hasReadableText)
  const previewBlocks: WorkBlock[] = []
  let usedCharacters = 0

  for (const block of visibleBlocks) {
    if (block.type === "separator") {
      if (previewBlocks.length === 0) continue
      const separatorText = block.content.trim() || "* * *"
      const nextTotal = usedCharacters + 2 + separatorText.length
      if (nextTotal > preferredCharLimit) break
      previewBlocks.push(block)
      usedCharacters = nextTotal
      continue
    }

    const text = getBlockText(block)
    const separatorLength = usedCharacters > 0 ? 2 : 0
    // Structured units are delivered whole or omitted. Truncating only a
    // string while keeping a larger structured payload is not a preview.
    const extraText = block.type === "letter"
      ? String(block.fields?.place_year ?? "") + String(block.fields?.date_signature ?? "")
      : block.type === "image"
        ? String(block.fields?.caption ?? "") + String(block.fields?.alt ?? "")
        : ""
    const structured = block.type === "table" || block.type === "letter" || block.type === "image"
    const nextTotal = usedCharacters + separatorLength + text.length + extraText.length

    if (nextTotal <= preferredCharLimit) {
      previewBlocks.push(block)
      usedCharacters = nextTotal
      continue
    }

    if (structured) break

    const remainingCharacters = preferredCharLimit - usedCharacters - separatorLength
    if (remainingCharacters <= 0) break
    const truncatedText = truncateTextForPreview(text, remainingCharacters)

    if (truncatedText) {
      previewBlocks.push(cloneBlockWithText(block, truncatedText))
    }

    break
  }

  return previewBlocks
}

export function getPreviewFallbackContent(
  fallbackContent: string | null | undefined,
  preferredCharLimit = DEFAULT_PREVIEW_CHAR_LIMIT
): string | null {
  if (!fallbackContent?.trim()) return null
  return truncateTextForPreview(fallbackContent, preferredCharLimit)
}
