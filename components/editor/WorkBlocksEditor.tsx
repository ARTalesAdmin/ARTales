"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import {
  createEmptyBlock,
  getTableBlockPlainText,
  getWorkBlockTypeOptions,
  normalizeTableBlockFields,
  validateTableBlockFields,
  type TableBlockAlignment,
  type TableBlockFields,
  type TableBlockResponsiveMode,
  type WorkBlock,
  type WorkBlockType,
} from "@/lib/blocks";
import StorageImageDisplay from "@/components/media/StorageImageDisplay";
import { createClient as createBrowserSupabaseClient } from "@/lib/supabase/client";
import {
  ARTALES_IMAGES_BUCKET,
  ARTALES_IMAGE_MAX_UPLOAD_BYTES,
  buildWorkInlineImageStoragePath,
  isAllowedArtalesImageMimeType,
} from "@/lib/storageImages";
import { slugify } from "@/lib/slug";

type Props = {
  blocks: WorkBlock[];
  setBlocks: React.Dispatch<React.SetStateAction<WorkBlock[]>>;
  workSlug?: string;
  workTitle?: string;
};

const LARGE_WORK_BLOCK_COUNT = 80;
const LARGE_WORK_CONTEXT_BEFORE = 5;
const LARGE_WORK_CONTEXT_AFTER = 5;
const LARGE_WORK_SMALL_JUMP = 10;
const LARGE_WORK_LARGE_JUMP = 100;

type ImageFieldName =
  | "image_request"
  | "storage_path"
  | "alt"
  | "caption"
  | "alignment"
  | "size"
  | "source_note";

function getTableFields(block: WorkBlock): TableBlockFields {
  return normalizeTableBlockFields(block.fields);
}

function getTableColumnCount(fields: TableBlockFields): number {
  if (fields.headers && fields.headers.length > 0) return fields.headers.length;
  return fields.rows[0]?.length ?? 0;
}

function normalizeTableShape(fields: TableBlockFields): TableBlockFields {
  const columnCount = Math.max(2, getTableColumnCount(fields));
  const rows =
    fields.rows.length > 0 ? fields.rows : [Array(columnCount).fill("")];
  const normalizedRows = rows.map((row) =>
    Array.from({ length: columnCount }).map((_, index) => row[index] ?? ""),
  );
  const headers = fields.headers
    ? Array.from({ length: columnCount }).map(
        (_, index) => fields.headers?.[index] ?? "",
      )
    : undefined;
  const alignment = Array.from({ length: columnCount }).map((_, index) =>
    fields.alignment?.[index] === "center" ||
    fields.alignment?.[index] === "right"
      ? fields.alignment[index]
      : "left",
  ) as TableBlockAlignment[];
  const columnBackgrounds = Array.from({ length: columnCount }).map(
    (_, index) => fields.column_backgrounds?.[index] ?? "",
  );
  const rowBackgrounds = normalizedRows.map(
    (_, index) => fields.row_backgrounds?.[index] ?? "",
  );
  const cellBackgrounds = normalizedRows.map((row, rowIndex) =>
    row.map(
      (_, columnIndex) =>
        fields.cell_backgrounds?.[rowIndex]?.[columnIndex] ?? "",
    ),
  );
  const columnWidths =
    fields.column_widths?.length === columnCount
      ? fields.column_widths
      : undefined;

  return {
    ...(headers ? { headers } : {}),
    rows: normalizedRows,
    caption: fields.caption ?? "",
    first_column_header: Boolean(fields.first_column_header),
    show_column_headers: fields.show_column_headers !== false,
    border_outer: Boolean(fields.border_outer),
    border_rows: Boolean(fields.border_rows),
    border_columns: Boolean(fields.border_columns),
    alignment,
    responsive_mode: fields.responsive_mode === "stack" ? "stack" : "scroll",
    ...(columnWidths ? { column_widths: columnWidths } : {}),
    column_backgrounds: columnBackgrounds,
    row_backgrounds: rowBackgrounds,
    cell_backgrounds: cellBackgrounds,
  };
}

function TableColorControl({
  label,
  value,
  onChange,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
}) {
  return (
    <label
      style={{
        display: "inline-flex",
        alignItems: "center",
        gap: "6px",
        fontSize: "12px",
        marginTop: "6px",
      }}
    >
      <span>{label}</span>
      <input
        type="color"
        value={value || "#efe5cd"}
        onChange={(event) => onChange(event.target.value)}
        title={label}
        style={{ width: "30px", height: "26px", padding: 0 }}
      />
      <button
        type="button"
        onClick={() => onChange("")}
        disabled={!value}
        style={{
          border: 0,
          background: "transparent",
          cursor: value ? "pointer" : "default",
          opacity: value ? 0.8 : 0.35,
          padding: "2px 4px",
          fontSize: "12px",
        }}
      >
        Bez barvy
      </button>
    </label>
  );
}

function collapseWhitespace(value: string) {
  return value.replace(/\s+/g, " ").trim();
}

function getBlockTextLength(block: WorkBlock) {
  if (block.type === "letter") {
    return String(block.fields?.body ?? block.content ?? "").length;
  }

  if (block.type === "table") {
    return getTableBlockPlainText(getTableFields(block)).length;
  }

  if (block.type === "image") {
    return String(
      block.fields?.caption ??
        block.fields?.source_note ??
        block.fields?.image_request ??
        block.content ??
        "",
    ).length;
  }

  return String(block.content ?? "").length;
}

function getBlockPreviewSource(block: WorkBlock) {
  if (block.type === "letter") {
    return String(
      block.fields?.body ?? block.content ?? block.fields?.place_year ?? "",
    );
  }

  if (block.type === "image") {
    return String(
      block.fields?.caption ??
        block.fields?.source_note ??
        block.fields?.image_request ??
        block.content ??
        "",
    );
  }

  if (block.type === "table") {
    return getTableBlockPlainText(getTableFields(block));
  }

  return String(block.content ?? "");
}

function getBlockFirstLinePreview(block: WorkBlock, maxLength = 78) {
  const firstLine = getBlockPreviewSource(block)
    .split(/\r?\n/)
    .map((line) => collapseWhitespace(line))
    .find(Boolean);

  if (!firstLine) {
    if (block.type === "separator") return "* * *";
    return "Bez textového náhledu";
  }

  return firstLine.length > maxLength
    ? `${firstLine.slice(0, maxLength - 1)}…`
    : firstLine;
}

function getBlockTypeName(block: WorkBlock) {
  if (block.type === "book_part") return "část";
  if (block.type === "chapter") return "kapitola";
  if (block.type === "headline") return "titulek";
  if (block.type === "letter") return "dopis";
  if (block.type === "image") return "obrázek";
  if (block.type === "table") return "tabulka";
  if (block.type === "separator") return "předěl";
  if (block.type === "quote") return "citace";
  if (block.type === "poem") return "báseň";
  if (block.type === "newspaper_article") return "novinový článek";
  if (block.type === "place_line") return "místo / datace";
  if (block.type === "note") return "poznámka";
  if (block.type === "footnote") return "poznámka pod čarou";
  if (block.type === "dedication") return "věnování";
  if (block.type === "preface") return "předmluva";
  if (block.type === "afterword") return "doslov";
  if (block.type === "acknowledgement") return "poděkování";
  return "odstavec";
}

function isOutlineBlock(block: WorkBlock) {
  return (
    block.type === "book_part" ||
    block.type === "chapter" ||
    block.type === "headline"
  );
}

function getBlockNavigationMeta(block: WorkBlock, index: number) {
  const length = getBlockTextLength(block);
  const typeName = getBlockTypeName(block);

  if (block.type === "separator") return `#${index + 1} · ${typeName}`;
  if (block.type === "image") return `#${index + 1} · ${typeName}`;
  if (block.type === "place_line") return `#${index + 1} · ${typeName}`;
  if (block.type === "footnote") return `#${index + 1} · ${typeName}`;

  return `#${index + 1} · ${typeName} · ${length} znaků`;
}

export default function WorkBlocksEditor({
  blocks,
  setBlocks,
  workSlug = "",
  workTitle = "",
}: Props) {
  const blockTypeOptions = useMemo(() => getWorkBlockTypeOptions(), []);
  const [highlightedBlockId, setHighlightedBlockId] = useState<string | null>(
    null,
  );
  const [imageUploadState, setImageUploadState] = useState<
    Record<string, { isUploading?: boolean; message?: string; error?: string }>
  >({});
  const [activeLargeBlockIndex, setActiveLargeBlockIndex] = useState(0);
  const [largeWorkJumpInput, setLargeWorkJumpInput] = useState("");
  const [bulkDeleteFrom, setBulkDeleteFrom] = useState("");
  const [bulkDeleteTo, setBulkDeleteTo] = useState("");
  const [bulkDeleteMessage, setBulkDeleteMessage] = useState<string | null>(
    null,
  );
  const pendingLargeWorkScrollBlockIdRef = useRef<string | null>(null);
  const uploadedInlineImagePathsRef = useRef<Set<string>>(new Set());

  const isLargeWorkMode = blocks.length > LARGE_WORK_BLOCK_COUNT;
  const lastBlockIndex = Math.max(0, blocks.length - 1);
  const safeActiveLargeBlockIndex = Math.min(
    Math.max(0, activeLargeBlockIndex),
    lastBlockIndex,
  );
  const visibleStartIndex = isLargeWorkMode
    ? Math.max(0, safeActiveLargeBlockIndex - LARGE_WORK_CONTEXT_BEFORE)
    : 0;
  const visibleEndIndex = isLargeWorkMode
    ? Math.min(
        blocks.length,
        safeActiveLargeBlockIndex + LARGE_WORK_CONTEXT_AFTER + 1,
      )
    : blocks.length;
  const visibleBlockEntries = useMemo(() => {
    if (!isLargeWorkMode) {
      return blocks.map((block, index) => ({ block, index }));
    }

    return blocks
      .slice(visibleStartIndex, visibleEndIndex)
      .map((block, offset) => ({ block, index: visibleStartIndex + offset }));
  }, [blocks, isLargeWorkMode, visibleEndIndex, visibleStartIndex]);

  useEffect(() => {
    if (activeLargeBlockIndex !== safeActiveLargeBlockIndex) {
      setActiveLargeBlockIndex(safeActiveLargeBlockIndex);
    }
  }, [activeLargeBlockIndex, safeActiveLargeBlockIndex]);

  useEffect(() => {
    const blockId = pendingLargeWorkScrollBlockIdRef.current;
    if (!blockId) return;

    pendingLargeWorkScrollBlockIdRef.current = null;

    window.requestAnimationFrame(() => {
      document
        .getElementById(`work-block-editor-${blockId}`)
        ?.scrollIntoView({ behavior: "smooth", block: "center" });
    });
  }, [safeActiveLargeBlockIndex, visibleEndIndex, visibleStartIndex]);

  function normalizeBlockForType(
    block: WorkBlock,
    type: WorkBlockType,
  ): WorkBlock {
    if (type === "letter") {
      return {
        ...block,
        type,
        content: block.content ?? "",
        fields: {
          place_year: block.fields?.place_year ?? "",
          body: block.fields?.body ?? block.content ?? "",
          date_signature: block.fields?.date_signature ?? "",
        },
      };
    }

    if (type === "image") {
      return {
        ...block,
        type,
        content: String(block.fields?.storage_path ?? block.content ?? ""),
        fields: {
          image_request: String(block.fields?.image_request ?? ""),
          storage_path: String(
            block.fields?.storage_path ?? block.content ?? "",
          ),
          alt: String(block.fields?.alt ?? ""),
          caption: String(block.fields?.caption ?? ""),
          alignment: String(block.fields?.alignment ?? "center"),
          size: String(block.fields?.size ?? "normal"),
          source_note: String(block.fields?.source_note ?? ""),
        },
      };
    }

    if (type === "table") {
      const existingFields =
        block.type === "table"
          ? getTableFields(block)
          : normalizeTableBlockFields(undefined);
      const fields = normalizeTableShape(
        existingFields.rows.length > 0
          ? existingFields
          : {
              headers: ["Sloupec 1", "Sloupec 2"],
              rows: [["", ""]],
              caption: block.content ?? "",
              first_column_header: false,
              alignment: ["left", "left"],
              responsive_mode: "scroll",
            },
      );

      return {
        ...block,
        type,
        content: getTableBlockPlainText(fields),
        fields,
      };
    }

    return {
      ...block,
      type,
      content: type === "separator" ? "* * *" : (block.content ?? ""),
      fields: undefined,
    };
  }

  function updateBlock(index: number, patch: Partial<WorkBlock>) {
    setBlocks((prev) =>
      prev.map((block, i) => (i === index ? { ...block, ...patch } : block)),
    );
  }

  function updateBlockType(index: number, type: WorkBlockType) {
    setBlocks((prev) =>
      prev.map((block, i) =>
        i === index ? normalizeBlockForType(block, type) : block,
      ),
    );
  }

  function updateLetterField(
    index: number,
    fieldName: "place_year" | "body" | "date_signature",
    value: string,
  ) {
    setBlocks((prev) =>
      prev.map((block, i) => {
        if (i !== index) return block;

        const nextFields = {
          place_year: block.fields?.place_year ?? "",
          body: block.fields?.body ?? block.content ?? "",
          date_signature: block.fields?.date_signature ?? "",
          [fieldName]: value,
        };

        return {
          ...block,
          content: fieldName === "body" ? value : String(nextFields.body ?? ""),
          fields: nextFields,
        };
      }),
    );
  }

  function updateImageField(
    index: number,
    fieldName: ImageFieldName,
    value: string,
  ) {
    setBlocks((prev) =>
      prev.map((block, i) => {
        if (i !== index) return block;

        const nextFields = {
          image_request: String(block.fields?.image_request ?? ""),
          storage_path: String(
            block.fields?.storage_path ?? block.content ?? "",
          ),
          alt: String(block.fields?.alt ?? ""),
          caption: String(block.fields?.caption ?? ""),
          alignment: String(block.fields?.alignment ?? "center"),
          size: String(block.fields?.size ?? "normal"),
          source_note: String(block.fields?.source_note ?? ""),
          [fieldName]: value,
        };

        return {
          ...block,
          content:
            fieldName === "storage_path"
              ? value
              : String(nextFields.storage_path ?? ""),
          fields: nextFields,
        };
      }),
    );
  }

  function updateTableFields(
    index: number,
    updater: (fields: TableBlockFields) => TableBlockFields,
  ) {
    setBlocks((prev) =>
      prev.map((block, i) => {
        if (i !== index) return block;
        const fields = normalizeTableShape(updater(getTableFields(block)));

        return {
          ...block,
          type: "table",
          content: getTableBlockPlainText(fields),
          fields,
        };
      }),
    );
  }

  function updateTableCaption(index: number, value: string) {
    updateTableFields(index, (fields) => ({ ...fields, caption: value }));
  }

  function updateTableHeader(
    index: number,
    columnIndex: number,
    value: string,
  ) {
    updateTableFields(index, (fields) => {
      const columnCount = Math.max(2, getTableColumnCount(fields));
      const headers = Array.from({ length: columnCount }).map(
        (_, i) => fields.headers?.[i] ?? "",
      );
      headers[columnIndex] = value;
      return { ...fields, headers };
    });
  }

  function updateTableCell(
    index: number,
    rowIndex: number,
    columnIndex: number,
    value: string,
  ) {
    updateTableFields(index, (fields) => ({
      ...fields,
      rows: fields.rows.map((row, i) =>
        i === rowIndex
          ? row.map((cell, j) => (j === columnIndex ? value : cell))
          : row,
      ),
    }));
  }

  function addTableRow(index: number) {
    updateTableFields(index, (fields) => {
      const columnCount = Math.max(2, getTableColumnCount(fields));
      return {
        ...fields,
        rows: [...fields.rows, Array(columnCount).fill("")],
        row_backgrounds: [...(fields.row_backgrounds ?? []), ""],
        cell_backgrounds: [
          ...(fields.cell_backgrounds ?? []),
          Array(columnCount).fill(""),
        ],
      };
    });
  }

  function removeTableRow(index: number, rowIndex: number) {
    updateTableFields(index, (fields) => ({
      ...fields,
      rows: fields.rows.filter((_, i) => i !== rowIndex),
      row_backgrounds: fields.row_backgrounds?.filter((_, i) => i !== rowIndex),
      cell_backgrounds: fields.cell_backgrounds?.filter((_, i) => i !== rowIndex),
    }));
  }

  function addTableColumn(index: number) {
    updateTableFields(index, (fields) => {
      const nextColumnNumber = Math.max(2, getTableColumnCount(fields)) + 1;
      return {
        ...fields,
        headers: fields.headers
          ? [...fields.headers, `Sloupec ${nextColumnNumber}`]
          : undefined,
        rows: fields.rows.map((row) => [...row, ""]),
        alignment: [...(fields.alignment ?? []), "left"],
        column_widths: undefined,
        column_backgrounds: [...(fields.column_backgrounds ?? []), ""],
        cell_backgrounds: fields.rows.map((_, rowIndex) => [
          ...(fields.cell_backgrounds?.[rowIndex] ?? []),
          "",
        ]),
      };
    });
  }

  function removeTableColumn(index: number, columnIndex: number) {
    updateTableFields(index, (fields) => {
      const columnCount = Math.max(2, getTableColumnCount(fields));
      if (columnCount <= 2) return fields;

      return {
        ...fields,
        headers: fields.headers?.filter((_, i) => i !== columnIndex),
        rows: fields.rows.map((row) => row.filter((_, i) => i !== columnIndex)),
        alignment: fields.alignment?.filter((_, i) => i !== columnIndex),
        column_widths: undefined,
        column_backgrounds: fields.column_backgrounds?.filter(
          (_, i) => i !== columnIndex,
        ),
        cell_backgrounds: fields.cell_backgrounds?.map((row) =>
          row.filter((_, i) => i !== columnIndex),
        ),
      };
    });
  }

  function updateTableResponsiveMode(
    index: number,
    mode: TableBlockResponsiveMode,
  ) {
    updateTableFields(index, (fields) => ({
      ...fields,
      responsive_mode: mode,
    }));
  }

  function updateTableFirstColumnHeader(index: number, enabled: boolean) {
    updateTableFields(index, (fields) => ({
      ...fields,
      first_column_header: enabled,
    }));
  }

  function updateTableShowColumnHeaders(index: number, enabled: boolean) {
    updateTableFields(index, (fields) => ({
      ...fields,
      show_column_headers: enabled,
    }));
  }

  function updateTableBorder(
    index: number,
    field: "border_outer" | "border_rows" | "border_columns",
    enabled: boolean,
  ) {
    updateTableFields(index, (fields) => ({
      ...fields,
      [field]: enabled,
    }));
  }

  function updateTableColumnBackground(
    index: number,
    columnIndex: number,
    color: string,
  ) {
    updateTableFields(index, (fields) => {
      const columnCount = Math.max(2, getTableColumnCount(fields));
      const backgrounds = Array.from({ length: columnCount }).map(
        (_, i) => fields.column_backgrounds?.[i] ?? "",
      );
      backgrounds[columnIndex] = color;
      return { ...fields, column_backgrounds: backgrounds };
    });
  }

  function updateTableRowBackground(
    index: number,
    rowIndex: number,
    color: string,
  ) {
    updateTableFields(index, (fields) => {
      const backgrounds = fields.rows.map(
        (_, i) => fields.row_backgrounds?.[i] ?? "",
      );
      backgrounds[rowIndex] = color;
      return { ...fields, row_backgrounds: backgrounds };
    });
  }

  function updateTableCellBackground(
    index: number,
    rowIndex: number,
    columnIndex: number,
    color: string,
  ) {
    updateTableFields(index, (fields) => {
      const columnCount = Math.max(2, getTableColumnCount(fields));
      const backgrounds = fields.rows.map((row, r) =>
        Array.from({ length: columnCount }).map(
          (_, c) => fields.cell_backgrounds?.[r]?.[c] ?? "",
        ),
      );
      backgrounds[rowIndex][columnIndex] = color;
      return { ...fields, cell_backgrounds: backgrounds };
    });
  }

  function setImageUploadPatch(
    blockId: string,
    patch: { isUploading?: boolean; message?: string; error?: string },
  ) {
    setImageUploadState((prev) => ({
      ...prev,
      [blockId]: { ...(prev[blockId] ?? {}), ...patch },
    }));
  }

  async function removeUnsavedInlineImage(path: string) {
    if (!uploadedInlineImagePathsRef.current.has(path)) return;

    try {
      const supabase = createBrowserSupabaseClient();
      const { error } = await supabase.storage
        .from(ARTALES_IMAGES_BUCKET)
        .remove([path]);

      if (!error) {
        uploadedInlineImagePathsRef.current.delete(path);
      }
    } catch {
      // Best-effort cleanup only. A failed cleanup must not block editing.
    }
  }

  async function uploadInlineImage(index: number, file: File | null) {
    const block = blocks[index];
    if (!block || block.type !== "image") return;

    setImageUploadPatch(block.id, { error: undefined, message: undefined });

    if (!file) return;

    if (!isAllowedArtalesImageMimeType(file.type)) {
      setImageUploadPatch(block.id, {
        error: "Podporované formáty jsou JPG, PNG a WebP.",
      });
      return;
    }

    if (file.size > ARTALES_IMAGE_MAX_UPLOAD_BYTES) {
      setImageUploadPatch(block.id, {
        error: "Soubor je příliš velký. Maximální velikost obrázku je 5 MB.",
      });
      return;
    }

    const slug = slugify(workSlug || workTitle);

    if (!slug) {
      setImageUploadPatch(block.id, {
        error:
          "Nejdřív vyplň název nebo slug díla. Podle něj se vytvoří cesta obrázku.",
      });
      return;
    }

    setImageUploadPatch(block.id, { isUploading: true });

    try {
      const previousPath = String(
        block.fields?.storage_path ?? block.content ?? "",
      ).trim();
      const storagePath = buildWorkInlineImageStoragePath({
        workSlug: slug,
        blockId: block.id,
        mimeType: file.type,
      });
      const supabase = createBrowserSupabaseClient();

      const { error } = await supabase.storage
        .from(ARTALES_IMAGES_BUCKET)
        .upload(storagePath, file, {
          cacheControl: "31536000",
          contentType: file.type,
          upsert: true,
        });

      if (error) {
        setImageUploadPatch(block.id, {
          isUploading: false,
          error: `Obrázek se nepodařilo nahrát: ${error.message}`,
        });
        return;
      }

      uploadedInlineImagePathsRef.current.add(storagePath);

      if (previousPath && previousPath !== storagePath) {
        await removeUnsavedInlineImage(previousPath);
      }

      updateImageField(index, "storage_path", storagePath);

      const currentAlt = String(block.fields?.alt ?? "").trim();
      if (!currentAlt) {
        updateImageField(
          index,
          "alt",
          workTitle.trim()
            ? `Ilustrace k dílu ${workTitle.trim()}`
            : "Ilustrace v díle",
        );
      }

      setImageUploadPatch(block.id, {
        isUploading: false,
        message:
          "Obrázek byl nahrán. Ulož dílo, aby se změna propsala do databáze.",
        error: undefined,
      });
    } finally {
      setImageUploadPatch(block.id, { isUploading: false });
    }
  }

  function addBlock(type: WorkBlockType = "paragraph") {
    setBlocks((prev) => [...prev, createEmptyBlock(type)]);
  }

  function focusInsertedLargeWorkBlock(index: number, blockId: string) {
    if (!isLargeWorkMode) return;

    setActiveLargeBlockIndex(index);
    setHighlightedBlockId(blockId);
    pendingLargeWorkScrollBlockIdRef.current = blockId;
    window.setTimeout(() => setHighlightedBlockId(null), 1600);
  }

  function insertBlockAfter(index: number, type: WorkBlockType = "paragraph") {
    const insertedBlock = createEmptyBlock(type);
    const insertedIndex = index + 1;

    setBlocks((prev) => {
      const next = [...prev];
      next.splice(insertedIndex, 0, insertedBlock);
      return next;
    });

    focusInsertedLargeWorkBlock(insertedIndex, insertedBlock.id);
  }

  function duplicateBlock(index: number) {
    const source = blocks[index];
    if (!source) return;

    const clonedBlock: WorkBlock = {
      ...source,
      id: crypto.randomUUID(),
      fields: source.fields ? { ...source.fields } : undefined,
      editor_note: source.editor_note ?? null,
    };

    setBlocks((prev) => {
      const next = [...prev];
      next.splice(index + 1, 0, clonedBlock);
      return next;
    });

    focusInsertedLargeWorkBlock(index + 1, clonedBlock.id);
  }

  const fieldStyle = {
    width: "100%",
    padding: "12px 14px",
    border: "1px solid rgba(13, 21, 40, 0.22)",
    borderRadius: "12px",
    background: "#fffefb",
    boxShadow: "inset 0 1px 0 rgba(255, 255, 255, 0.85)",
    fontSize: "15px",
  } as const;

  const compactFieldStyle = {
    ...fieldStyle,
    padding: "10px 12px",
  } as const;

  const editorButtonStyle = {
    padding: "7px 10px",
    border: "1px solid rgba(13, 21, 40, 0.2)",
    borderRadius: "999px",
    background: "#fffefb",
    color: "#0d1528",
    cursor: "pointer",
    fontSize: "13px",
    fontWeight: 700,
  } as const;

  const quickAddButtonStyle = {
    padding: "9px 12px",
    border: "1px solid rgba(13, 21, 40, 0.18)",
    borderRadius: "999px",
    background: "#fffefb",
    color: "#0d1528",
    cursor: "pointer",
    fontSize: "13px",
    fontWeight: 700,
  } as const;

  function removeBlock(index: number) {
    setBlocks((prev) => {
      const next = prev.filter((_, i) => i !== index);
      return next.length > 0 ? next : [createEmptyBlock("chapter")];
    });
  }

  function deleteBlockRange(startIndex: number, endIndex: number) {
    if (blocks.length === 0) return;

    const safeStartIndex = Math.min(
      Math.max(0, startIndex),
      Math.max(0, blocks.length - 1),
    );
    const safeEndIndex = Math.min(
      Math.max(safeStartIndex, endIndex),
      Math.max(0, blocks.length - 1),
    );
    const removedCount = safeEndIndex - safeStartIndex + 1;
    const startNumber = safeStartIndex + 1;
    const endNumber = safeEndIndex + 1;

    const confirmed = window.confirm(
      `Smazat ${removedCount} ${removedCount === 1 ? "blok" : removedCount < 5 ? "bloky" : "bloků"} (${startNumber}–${endNumber})? Tato změna se do databáze propíše až po uložení díla.`,
    );

    if (!confirmed) return;

    const nextBlocks = blocks.filter(
      (_, index) => index < safeStartIndex || index > safeEndIndex,
    );
    const finalBlocks =
      nextBlocks.length > 0 ? nextBlocks : [createEmptyBlock("chapter")];

    setBlocks(finalBlocks);
    setActiveLargeBlockIndex(
      Math.min(safeStartIndex, Math.max(0, finalBlocks.length - 1)),
    );
    setBulkDeleteFrom("");
    setBulkDeleteTo("");
    setBulkDeleteMessage(
      nextBlocks.length > 0
        ? `Smazáno ${removedCount} ${removedCount === 1 ? "blok" : removedCount < 5 ? "bloky" : "bloků"}. Pro trvalé uložení změny klikni na Uložit.`
        : `Smazáno ${removedCount} ${removedCount === 1 ? "blok" : removedCount < 5 ? "bloky" : "bloků"}. V editoru zůstal jeden prázdný blok, aby bylo možné začít znovu. Před uložením doplň obsah.`,
    );
  }

  function deleteTypedBlockRange() {
    const parsedStart = Number.parseInt(bulkDeleteFrom, 10);
    const parsedEnd = Number.parseInt(bulkDeleteTo || bulkDeleteFrom, 10);

    if (!Number.isFinite(parsedStart) || !Number.isFinite(parsedEnd)) {
      setBulkDeleteMessage(
        "Zadej platný rozsah bloků, například od 120 do 180.",
      );
      return;
    }

    const startIndex = Math.min(parsedStart, parsedEnd) - 1;
    const endIndex = Math.max(parsedStart, parsedEnd) - 1;
    deleteBlockRange(startIndex, endIndex);
  }

  function deleteAllBlocks() {
    if (blocks.length === 0) return;

    const confirmed = window.confirm(
      `Smazat všech ${blocks.length} bloků? Tato změna se do databáze propíše až po uložení díla. Doporučení: před tím si stáhni zálohu bloků z hlavní stránky editoru.`,
    );

    if (!confirmed) return;

    const removedCount = blocks.length;
    setBlocks([createEmptyBlock("chapter")]);
    setActiveLargeBlockIndex(0);
    setBulkDeleteFrom("");
    setBulkDeleteTo("");
    setBulkDeleteMessage(
      `Smazáno všech ${removedCount} bloků. V editoru zůstal jeden prázdný blok, aby bylo možné začít znovu. Před uložením doplň obsah.`,
    );
  }

  function moveBlock(index: number, direction: -1 | 1) {
    setBlocks((prev) => {
      const targetIndex = index + direction;
      if (targetIndex < 0 || targetIndex >= prev.length) return prev;

      const next = [...prev];
      const current = next[index];
      next[index] = next[targetIndex];
      next[targetIndex] = current;
      return next;
    });
  }

  function clampBlockIndex(index: number) {
    return Math.min(Math.max(0, index), Math.max(0, blocks.length - 1));
  }

  function focusLargeWorkBlock(index: number, shouldScroll = true) {
    const nextIndex = clampBlockIndex(index);
    const block = blocks[nextIndex];
    if (!block) return;

    setActiveLargeBlockIndex(nextIndex);
    setHighlightedBlockId(block.id);

    if (shouldScroll) {
      pendingLargeWorkScrollBlockIdRef.current = block.id;
    }

    window.setTimeout(() => setHighlightedBlockId(null), 1600);
  }

  function jumpToTypedBlock() {
    const parsed = Number.parseInt(largeWorkJumpInput, 10);
    if (!Number.isFinite(parsed)) return;

    focusLargeWorkBlock(parsed - 1);
    setLargeWorkJumpInput("");
  }

  function scrollToBlock(blockId: string) {
    if (isLargeWorkMode) {
      const blockIndex = blocks.findIndex((block) => block.id === blockId);
      if (blockIndex < 0) return;

      focusLargeWorkBlock(blockIndex);
      return;
    }

    const element = document.getElementById(`work-block-editor-${blockId}`);
    if (!element) return;

    element.scrollIntoView({ behavior: "smooth", block: "start" });
    setHighlightedBlockId(blockId);
    window.setTimeout(() => setHighlightedBlockId(null), 1600);
  }

  return (
    <section
      style={{
        border: "1px solid rgba(13, 21, 40, 0.16)",
        borderRadius: "24px",
        background: "rgba(255, 253, 247, 0.82)",
        boxShadow: "0 18px 44px rgba(13, 21, 40, 0.08)",
        padding: "24px",
        display: "grid",
        gap: "18px",
      }}
    >
      <div>
        <h2 style={{ marginTop: 0, marginBottom: "8px" }}>Obsahové bloky</h2>
        <a href="/member/block-formats" style={{fontSize:13}}>Správa výchozích formátů typů bloků</a>
        <p style={{ margin: 0, opacity: 0.8 }}>
          Skládej text z předdefinovaných bloků. Obrázkový blok je samostatný
          celek mezi odstavci: editor může rovnou nahrát soubor, doplnit alt
          text, popisek a kredit. Prázdný image blok lze uložit jako draft, ale
          před zveřejněním je potřeba obrázky doplnit.
        </p>
        {isLargeWorkMode ? (
          <div
            role="status"
            style={{
              border: "1px solid rgba(199, 163, 90, 0.42)",
              borderRadius: "16px",
              background: "#fff8ed",
              color: "#4a3218",
              marginTop: "14px",
              padding: "12px 14px",
              fontSize: "14px",
              lineHeight: 1.5,
            }}
          >
            Velké dílo: editor zobrazuje aktivní blok a několik bloků před ním i
            za ním. Celý obsah se uloží najednou tlačítkem Uložit, ale stránka
            nemusí současně renderovat všechny bloky románu.
          </div>
        ) : null}
      </div>

      <div
        style={{
          display: "grid",
          gridTemplateColumns: "minmax(0, 1fr) minmax(220px, 280px)",
          gap: "20px",
          alignItems: "start",
        }}
      >
        <div style={{ display: "grid", gap: "16px" }}>
          {isLargeWorkMode ? (
            <div
              style={{
                border: "1px solid rgba(13, 21, 40, 0.14)",
                borderRadius: "16px",
                background: "#fffdf8",
                padding: "12px 14px",
                display: "grid",
                gap: "12px",
              }}
            >
              <div
                style={{
                  display: "flex",
                  gap: "10px",
                  flexWrap: "wrap",
                  alignItems: "center",
                  justifyContent: "space-between",
                }}
              >
                <strong>
                  Aktivní blok {safeActiveLargeBlockIndex + 1} z {blocks.length}
                  {" · "}
                  zobrazeno {visibleStartIndex + 1}–{visibleEndIndex}
                </strong>
                <div style={{ display: "flex", gap: "8px", flexWrap: "wrap" }}>
                  <button
                    type="button"
                    disabled={safeActiveLargeBlockIndex <= 0}
                    onClick={() =>
                      focusLargeWorkBlock(
                        safeActiveLargeBlockIndex - LARGE_WORK_LARGE_JUMP,
                      )
                    }
                    style={{
                      ...editorButtonStyle,
                      opacity: safeActiveLargeBlockIndex <= 0 ? 0.45 : 1,
                      cursor:
                        safeActiveLargeBlockIndex <= 0
                          ? "not-allowed"
                          : "pointer",
                    }}
                  >
                    O 100 zpět
                  </button>
                  <button
                    type="button"
                    disabled={safeActiveLargeBlockIndex <= 0}
                    onClick={() =>
                      focusLargeWorkBlock(
                        safeActiveLargeBlockIndex - LARGE_WORK_SMALL_JUMP,
                      )
                    }
                    style={{
                      ...editorButtonStyle,
                      opacity: safeActiveLargeBlockIndex <= 0 ? 0.45 : 1,
                      cursor:
                        safeActiveLargeBlockIndex <= 0
                          ? "not-allowed"
                          : "pointer",
                    }}
                  >
                    O 10 zpět
                  </button>
                  <button
                    type="button"
                    disabled={safeActiveLargeBlockIndex <= 0}
                    onClick={() =>
                      focusLargeWorkBlock(safeActiveLargeBlockIndex - 1)
                    }
                    style={{
                      ...editorButtonStyle,
                      opacity: safeActiveLargeBlockIndex <= 0 ? 0.45 : 1,
                      cursor:
                        safeActiveLargeBlockIndex <= 0
                          ? "not-allowed"
                          : "pointer",
                    }}
                  >
                    Předchozí blok
                  </button>
                  <button
                    type="button"
                    disabled={safeActiveLargeBlockIndex >= lastBlockIndex}
                    onClick={() =>
                      focusLargeWorkBlock(safeActiveLargeBlockIndex + 1)
                    }
                    style={{
                      ...editorButtonStyle,
                      opacity:
                        safeActiveLargeBlockIndex >= lastBlockIndex ? 0.45 : 1,
                      cursor:
                        safeActiveLargeBlockIndex >= lastBlockIndex
                          ? "not-allowed"
                          : "pointer",
                    }}
                  >
                    Další blok
                  </button>
                  <button
                    type="button"
                    disabled={safeActiveLargeBlockIndex >= lastBlockIndex}
                    onClick={() =>
                      focusLargeWorkBlock(
                        safeActiveLargeBlockIndex + LARGE_WORK_SMALL_JUMP,
                      )
                    }
                    style={{
                      ...editorButtonStyle,
                      opacity:
                        safeActiveLargeBlockIndex >= lastBlockIndex ? 0.45 : 1,
                      cursor:
                        safeActiveLargeBlockIndex >= lastBlockIndex
                          ? "not-allowed"
                          : "pointer",
                    }}
                  >
                    O 10 dál
                  </button>
                  <button
                    type="button"
                    disabled={safeActiveLargeBlockIndex >= lastBlockIndex}
                    onClick={() =>
                      focusLargeWorkBlock(
                        safeActiveLargeBlockIndex + LARGE_WORK_LARGE_JUMP,
                      )
                    }
                    style={{
                      ...editorButtonStyle,
                      opacity:
                        safeActiveLargeBlockIndex >= lastBlockIndex ? 0.45 : 1,
                      cursor:
                        safeActiveLargeBlockIndex >= lastBlockIndex
                          ? "not-allowed"
                          : "pointer",
                    }}
                  >
                    O 100 dál
                  </button>
                </div>
              </div>

              <div
                style={{
                  display: "flex",
                  gap: "8px",
                  flexWrap: "wrap",
                  alignItems: "center",
                }}
              >
                <label
                  htmlFor="large-work-jump-block"
                  style={{ fontSize: "13px", fontWeight: 700 }}
                >
                  Přejít na blok
                </label>
                <input
                  id="large-work-jump-block"
                  type="number"
                  min={1}
                  max={blocks.length}
                  value={largeWorkJumpInput}
                  onChange={(event) =>
                    setLargeWorkJumpInput(event.target.value)
                  }
                  onKeyDown={(event) => {
                    if (event.key === "Enter") {
                      event.preventDefault();
                      jumpToTypedBlock();
                    }
                  }}
                  placeholder={`1–${blocks.length}`}
                  style={{
                    ...compactFieldStyle,
                    width: "120px",
                    padding: "8px 10px",
                  }}
                />
                <button
                  type="button"
                  onClick={jumpToTypedBlock}
                  style={editorButtonStyle}
                >
                  Přejít
                </button>
              </div>
            </div>
          ) : null}

          <div
            style={{
              border: "1px solid rgba(154, 62, 62, 0.22)",
              borderRadius: "16px",
              background: "#fff8f6",
              padding: "12px 14px",
              display: "grid",
              gap: "10px",
            }}
          >
            <div>
              <strong>Hromadné mazání bloků</strong>
              <p style={{ margin: "4px 0 0", fontSize: "13px", opacity: 0.78 }}>
                Rozsah je číslovaný podle celého díla. Po potvrzení se pole
                vyčistí; změna se uloží až tlačítkem Uložit.
              </p>
            </div>

            <div
              style={{
                display: "flex",
                gap: "8px",
                flexWrap: "wrap",
                alignItems: "center",
              }}
            >
              <label
                htmlFor="bulk-delete-from"
                style={{ fontSize: "13px", fontWeight: 700 }}
              >
                Od
              </label>
              <input
                id="bulk-delete-from"
                type="number"
                min={1}
                value={bulkDeleteFrom}
                onChange={(event) => setBulkDeleteFrom(event.target.value)}
                placeholder="1"
                style={{
                  ...compactFieldStyle,
                  width: "92px",
                  padding: "8px 10px",
                }}
              />

              <label
                htmlFor="bulk-delete-to"
                style={{ fontSize: "13px", fontWeight: 700 }}
              >
                do
              </label>
              <input
                id="bulk-delete-to"
                type="number"
                min={1}
                value={bulkDeleteTo}
                onChange={(event) => setBulkDeleteTo(event.target.value)}
                onKeyDown={(event) => {
                  if (event.key === "Enter") {
                    event.preventDefault();
                    deleteTypedBlockRange();
                  }
                }}
                placeholder={String(blocks.length)}
                style={{
                  ...compactFieldStyle,
                  width: "92px",
                  padding: "8px 10px",
                }}
              />

              <button
                type="button"
                onClick={deleteTypedBlockRange}
                style={{
                  ...editorButtonStyle,
                  border: "1px solid rgba(154, 62, 62, 0.35)",
                  background: "#fff4f2",
                  color: "#782222",
                }}
              >
                Smazat rozsah
              </button>

              <button
                type="button"
                onClick={deleteAllBlocks}
                style={{
                  ...editorButtonStyle,
                  border: "1px solid rgba(154, 62, 62, 0.48)",
                  background: "#782222",
                  color: "#fff",
                }}
              >
                Smazat vše
              </button>
            </div>

            {bulkDeleteMessage ? (
              <p
                style={{
                  margin: 0,
                  color: "#782222",
                  fontSize: "13px",
                  lineHeight: 1.45,
                }}
              >
                {bulkDeleteMessage}
              </p>
            ) : null}
          </div>

          {visibleBlockEntries.map(({ block, index }) => {
            const selectedTypeMeta =
              blockTypeOptions.find((option) => option.value === block.type) ??
              blockTypeOptions[0];

            const isLetter = block.type === "letter";
            const isImage = block.type === "image";
            const isTable = block.type === "table";
            const isSeparator = block.type === "separator";
            const isActiveLargeBlock =
              isLargeWorkMode && index === safeActiveLargeBlockIndex;
            const isHighlighted = highlightedBlockId === block.id;

            return (
              <article
                key={block.id}
                id={`work-block-editor-${block.id}`}
                style={{
                  border:
                    isHighlighted || isActiveLargeBlock
                      ? "2px solid #c7a35a"
                      : "1px solid rgba(13, 21, 40, 0.16)",
                  borderRadius: "20px",
                  background: "#fffdf8",
                  boxShadow:
                    isHighlighted || isActiveLargeBlock
                      ? "0 0 0 4px rgba(199, 163, 90, 0.16), 0 14px 34px rgba(13, 21, 40, 0.09)"
                      : "0 10px 26px rgba(13, 21, 40, 0.06)",
                  padding: "18px",
                  display: "grid",
                  gap: "12px",
                  scrollMarginTop: "24px",
                  transition: "border-color 160ms ease, box-shadow 160ms ease",
                }}
              >
                <div
                  style={{
                    display: "flex",
                    gap: "10px",
                    flexWrap: "wrap",
                    alignItems: "center",
                    justifyContent: "space-between",
                  }}
                >
                  <strong>
                    Blok {index + 1}: {selectedTypeMeta.label}
                    {isActiveLargeBlock ? " · aktivní" : ""}
                  </strong>

                  <div
                    style={{ display: "flex", gap: "8px", flexWrap: "wrap" }}
                  >
                    <button
                      type="button"
                      onClick={() => moveBlock(index, -1)}
                      style={editorButtonStyle}
                    >
                      ↑ Nahoru
                    </button>

                    <button
                      type="button"
                      onClick={() => moveBlock(index, 1)}
                      style={editorButtonStyle}
                    >
                      ↓ Dolů
                    </button>

                    <button
                      type="button"
                      onClick={() => duplicateBlock(index)}
                      style={editorButtonStyle}
                    >
                      ⧉ Duplikovat
                    </button>

                    <button
                      type="button"
                      onClick={() => insertBlockAfter(index, "paragraph")}
                      style={editorButtonStyle}
                    >
                      + Za blok
                    </button>

                    <button
                      type="button"
                      onClick={() => removeBlock(index)}
                      style={{
                        ...editorButtonStyle,
                        border: "1px solid rgba(154, 62, 62, 0.35)",
                        background: "#fff4f2",
                        color: "#782222",
                      }}
                    >
                      Smazat
                    </button>
                  </div>
                </div>

                <div>
                  <label
                    htmlFor={`block-type-${block.id}`}
                    style={{
                      display: "block",
                      marginBottom: "6px",
                      fontWeight: 600,
                    }}
                  >
                    Typ bloku
                  </label>

                  <select
                    id={`block-type-${block.id}`}
                    value={block.type}
                    onChange={(e) =>
                      updateBlockType(index, e.target.value as WorkBlockType)
                    }
                    style={compactFieldStyle}
                  >
                    {blockTypeOptions.map((option) => (
                      <option key={option.value} value={option.value}>
                        {option.label}
                      </option>
                    ))}
                  </select>

                  <p
                    style={{
                      margin: "8px 0 0 0",
                      fontSize: "14px",
                      opacity: 0.75,
                    }}
                  >
                    {selectedTypeMeta.help}
                  </p>
                </div>

                {isLetter ? (
                  <>
                    <div>
                      <label
                        htmlFor={`block-letter-place-year-${block.id}`}
                        style={{
                          display: "block",
                          marginBottom: "6px",
                          fontWeight: 600,
                        }}
                      >
                        Místo / letopočet
                      </label>
                      <input
                        id={`block-letter-place-year-${block.id}`}
                        type="text"
                        value={String(block.fields?.place_year ?? "")}
                        onChange={(e) =>
                          updateLetterField(index, "place_year", e.target.value)
                        }
                        placeholder="Např. Whitby, 1897"
                        style={fieldStyle}
                      />
                    </div>

                    <div>
                      <label
                        htmlFor={`block-letter-body-${block.id}`}
                        style={{
                          display: "block",
                          marginBottom: "6px",
                          fontWeight: 600,
                        }}
                      >
                        Tělo dopisu
                      </label>
                      <textarea
                        id={`block-letter-body-${block.id}`}
                        value={String(
                          block.fields?.body ?? block.content ?? "",
                        )}
                        onChange={(e) =>
                          updateLetterField(index, "body", e.target.value)
                        }
                        rows={8}
                        required
                        style={{
                          ...fieldStyle,
                          resize: "vertical",
                          whiteSpace: "pre-wrap",
                        }}
                      />
                    </div>

                    <div>
                      <label
                        htmlFor={`block-letter-date-signature-${block.id}`}
                        style={{
                          display: "block",
                          marginBottom: "6px",
                          fontWeight: 600,
                        }}
                      >
                        Datum / podpis
                      </label>
                      <input
                        id={`block-letter-date-signature-${block.id}`}
                        type="text"
                        value={String(block.fields?.date_signature ?? "")}
                        onChange={(e) =>
                          updateLetterField(
                            index,
                            "date_signature",
                            e.target.value,
                          )
                        }
                        placeholder="Např. 12. května, Mina"
                        style={fieldStyle}
                      />
                    </div>
                  </>
                ) : isTable ? (
                  (() => {
                    const tableFields = normalizeTableShape(
                      getTableFields(block),
                    );
                    const tableError = validateTableBlockFields(tableFields);
                    const columnCount = Math.max(
                      2,
                      getTableColumnCount(tableFields),
                    );

                    return (
                      <div style={{ display: "grid", gap: "14px" }}>
                        <div>
                          <label
                            htmlFor={`block-table-caption-${block.id}`}
                            style={{
                              display: "block",
                              marginBottom: "6px",
                              fontWeight: 600,
                            }}
                          >
                            Caption / nadpis tabulky
                          </label>
                          <input
                            id={`block-table-caption-${block.id}`}
                            type="text"
                            value={tableFields.caption ?? ""}
                            onChange={(e) =>
                              updateTableCaption(index, e.target.value)
                            }
                            placeholder="Nepovinný popisek tabulky"
                            style={fieldStyle}
                          />
                        </div>

                        {tableError ? (
                          <div
                            role="status"
                            style={{
                              border: "1px solid rgba(154, 62, 62, 0.32)",
                              borderRadius: "14px",
                              background: "#fff4f2",
                              color: "#782222",
                              padding: "10px 12px",
                              fontSize: "14px",
                              lineHeight: 1.45,
                            }}
                          >
                            {tableError}
                          </div>
                        ) : null}

                        <div
                          style={{
                            display: "flex",
                            gap: "10px",
                            flexWrap: "wrap",
                            alignItems: "center",
                          }}
                        >
                          <button
                            type="button"
                            onClick={() => addTableRow(index)}
                            style={editorButtonStyle}
                          >
                            + Řádek
                          </button>
                          <button
                            type="button"
                            onClick={() => addTableColumn(index)}
                            style={editorButtonStyle}
                          >
                            + Sloupec
                          </button>
                          <label
                            style={{
                              display: "inline-flex",
                              gap: "8px",
                              alignItems: "center",
                              fontSize: "14px",
                            }}
                          >
                            <input
                              type="checkbox"
                              checked={tableFields.show_column_headers !== false}
                              onChange={(e) =>
                                updateTableShowColumnHeaders(
                                  index,
                                  e.target.checked,
                                )
                              }
                            />
                            Zobrazit hlavičku sloupců v Readeru
                          </label>
                          <label
                            style={{
                              display: "inline-flex",
                              gap: "8px",
                              alignItems: "center",
                              fontSize: "14px",
                            }}
                          >
                            <input
                              type="checkbox"
                              checked={Boolean(tableFields.first_column_header)}
                              onChange={(e) =>
                                updateTableFirstColumnHeader(
                                  index,
                                  e.target.checked,
                                )
                              }
                            />
                            První sloupec je hlavička řádku
                          </label>
                          <label
                            style={{
                              display: "inline-flex",
                              gap: "8px",
                              alignItems: "center",
                              fontSize: "14px",
                            }}
                          >
                            Mobilní režim
                            <select
                              value={tableFields.responsive_mode ?? "scroll"}
                              onChange={(e) =>
                                updateTableResponsiveMode(
                                  index,
                                  e.target.value as TableBlockResponsiveMode,
                                )
                              }
                              style={{
                                ...compactFieldStyle,
                                width: "150px",
                                padding: "8px 10px",
                              }}
                            >
                              <option value="scroll">Horizontální posun</option>
                              <option value="stack">Stack později</option>
                            </select>
                          </label>
                        </div>

                        <div
                          style={{
                            display: "flex",
                            gap: "14px",
                            flexWrap: "wrap",
                            alignItems: "center",
                            padding: "10px 12px",
                            borderRadius: "12px",
                            background: "#fbf7ed",
                            border: "1px solid rgba(13, 21, 40, 0.1)",
                          }}
                        >
                          <strong style={{ fontSize: "13px" }}>
                            Ohraničení
                          </strong>
                          {[
                            ["border_outer", "Vnější rám"],
                            ["border_rows", "Vodorovné linky"],
                            ["border_columns", "Svislé linky"],
                          ].map(([field, label]) => (
                            <label
                              key={field}
                              style={{
                                display: "inline-flex",
                                gap: "6px",
                                alignItems: "center",
                                fontSize: "13px",
                              }}
                            >
                              <input
                                type="checkbox"
                                checked={Boolean(
                                  tableFields[
                                    field as
                                      | "border_outer"
                                      | "border_rows"
                                      | "border_columns"
                                  ],
                                )}
                                onChange={(event) =>
                                  updateTableBorder(
                                    index,
                                    field as
                                      | "border_outer"
                                      | "border_rows"
                                      | "border_columns",
                                    event.target.checked,
                                  )
                                }
                              />
                              {label}
                            </label>
                          ))}
                          <span style={{ fontSize: "12px", opacity: 0.7 }}>
                            Bez všech tří voleb je tabulka pouze textově
                            uspořádaná.
                          </span>
                        </div>

                        {tableFields.show_column_headers === false ? (
                          <p
                            style={{
                              margin: 0,
                              fontSize: "12px",
                              opacity: 0.72,
                            }}
                          >
                            Názvy „Sloupec 1…“ zůstávají v editoru pro
                            orientaci, ale v Readeru se nevykreslí.
                          </p>
                        ) : null}

                        <div
                          style={{
                            overflowX: "auto",
                            border: "1px solid rgba(13, 21, 40, 0.14)",
                            borderRadius: "14px",
                          }}
                        >
                          <table
                            style={{
                              borderCollapse: "collapse",
                              minWidth: `${Math.max(columnCount * 180, 420)}px`,
                              width: "100%",
                            }}
                          >
                            <thead>
                              <tr>
                                {Array.from({ length: columnCount }).map(
                                  (_, columnIndex) => (
                                    <th
                                      key={`header-${columnIndex}`}
                                      style={{
                                        borderBottom:
                                          "1px solid rgba(13, 21, 40, 0.12)",
                                        padding: "8px",
                                        textAlign: "left",
                                        background: "#f7f0df",
                                      }}
                                    >
                                      <input
                                        type="text"
                                        value={
                                          tableFields.headers?.[columnIndex] ??
                                          ""
                                        }
                                        onChange={(e) =>
                                          updateTableHeader(
                                            index,
                                            columnIndex,
                                            e.target.value,
                                          )
                                        }
                                        placeholder={`Hlavička ${columnIndex + 1}`}
                                        style={{
                                          ...compactFieldStyle,
                                          minWidth: "150px",
                                        }}
                                      />
                                      <button
                                        type="button"
                                        disabled={columnCount <= 2}
                                        onClick={() =>
                                          removeTableColumn(index, columnIndex)
                                        }
                                        style={{
                                          ...editorButtonStyle,
                                          marginTop: "6px",
                                          opacity: columnCount <= 2 ? 0.45 : 1,
                                        }}
                                      >
                                        Odebrat sloupec
                                      </button>
                                      <TableColorControl
                                        label="Pozadí sloupce"
                                        value={
                                          tableFields.column_backgrounds?.[
                                            columnIndex
                                          ] ?? ""
                                        }
                                        onChange={(color) =>
                                          updateTableColumnBackground(
                                            index,
                                            columnIndex,
                                            color,
                                          )
                                        }
                                      />
                                    </th>
                                  ),
                                )}
                                <th
                                  style={{
                                    borderBottom:
                                      "1px solid rgba(13, 21, 40, 0.12)",
                                    padding: "8px",
                                    width: "1%",
                                  }}
                                >
                                  Akce
                                </th>
                              </tr>
                            </thead>
                            <tbody>
                              {tableFields.rows.map((row, rowIndex) => (
                                <tr key={`row-${rowIndex}`}>
                                  {Array.from({ length: columnCount }).map(
                                    (_, columnIndex) => (
                                      <td
                                        key={`cell-${rowIndex}-${columnIndex}`}
                                        style={{
                                          borderTop:
                                            "1px solid rgba(13, 21, 40, 0.08)",
                                          padding: "8px",
                                          verticalAlign: "top",
                                        }}
                                      >
                                        <textarea
                                          value={row[columnIndex] ?? ""}
                                          onChange={(e) =>
                                            updateTableCell(
                                              index,
                                              rowIndex,
                                              columnIndex,
                                              e.target.value,
                                            )
                                          }
                                          rows={2}
                                          style={{
                                            ...compactFieldStyle,
                                            minWidth: "150px",
                                            resize: "vertical",
                                          }}
                                        />
                                        <TableColorControl
                                          label="Pozadí buňky"
                                          value={
                                            tableFields.cell_backgrounds?.[
                                              rowIndex
                                            ]?.[columnIndex] ?? ""
                                          }
                                          onChange={(color) =>
                                            updateTableCellBackground(
                                              index,
                                              rowIndex,
                                              columnIndex,
                                              color,
                                            )
                                          }
                                        />
                                      </td>
                                    ),
                                  )}
                                  <td
                                    style={{
                                      borderTop:
                                        "1px solid rgba(13, 21, 40, 0.08)",
                                      padding: "8px",
                                      verticalAlign: "top",
                                    }}
                                  >
                                    <TableColorControl
                                      label="Pozadí řádku"
                                      value={
                                        tableFields.row_backgrounds?.[
                                          rowIndex
                                        ] ?? ""
                                      }
                                      onChange={(color) =>
                                        updateTableRowBackground(
                                          index,
                                          rowIndex,
                                          color,
                                        )
                                      }
                                    />
                                    <button
                                      type="button"
                                      disabled={tableFields.rows.length <= 1}
                                      onClick={() =>
                                        removeTableRow(index, rowIndex)
                                      }
                                      style={{
                                        ...editorButtonStyle,
                                        opacity:
                                          tableFields.rows.length <= 1
                                            ? 0.45
                                            : 1,
                                      }}
                                    >
                                      Smazat řádek
                                    </button>
                                  </td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
                        </div>

                        <div
                          style={{
                            border: "1px solid rgba(13, 21, 40, 0.12)",
                            borderRadius: "14px",
                            background: "#fbf7ed",
                            padding: "12px",
                            overflowX: "auto",
                          }}
                        >
                          <strong>Náhled tabulky</strong>
                          <table
                            style={{
                              borderCollapse: "collapse",
                              border: tableFields.border_outer
                                ? "1px solid rgba(13, 21, 40, 0.22)"
                                : "none",
                              marginTop: "8px",
                              minWidth: `${Math.max(columnCount * 150, 360)}px`,
                              width: "100%",
                            }}
                          >
                            {tableFields.caption ? (
                              <caption
                                style={{
                                  captionSide: "top",
                                  textAlign: "left",
                                  padding: "6px",
                                }}
                              >
                                {tableFields.caption}
                              </caption>
                            ) : null}
                            {tableFields.show_column_headers !== false &&
                            tableFields.headers &&
                            tableFields.headers.length > 0 ? (
                              <thead>
                                <tr>
                                  {tableFields.headers.map(
                                    (header, cellIndex) => (
                                      <th
                                        key={`preview-header-${cellIndex}`}
                                        scope="col"
                                        style={{
                                          borderTop: "none",
                                          borderLeft:
                                            tableFields.border_columns &&
                                            cellIndex > 0
                                              ? "1px solid rgba(13, 21, 40, 0.16)"
                                              : "none",
                                          borderBottom: tableFields.border_rows
                                            ? "1px solid rgba(13, 21, 40, 0.16)"
                                            : "none",
                                          backgroundColor:
                                            tableFields.column_backgrounds?.[
                                              cellIndex
                                            ] || undefined,
                                          padding: "6px",
                                          textAlign: "left",
                                        }}
                                      >
                                        {header}
                                      </th>
                                    ),
                                  )}
                                </tr>
                              </thead>
                            ) : null}
                            <tbody>
                              {tableFields.rows.map((row, rowIndex) => (
                                <tr key={`preview-row-${rowIndex}`}>
                                  {row.map((cell, cellIndex) =>
                                    tableFields.first_column_header &&
                                    cellIndex === 0 ? (
                                      <th
                                        key={`preview-cell-${rowIndex}-${cellIndex}`}
                                        scope="row"
                                        style={{
                                          borderTop:
                                            tableFields.border_rows &&
                                            (rowIndex > 0 ||
                                              tableFields.show_column_headers !==
                                                false)
                                              ? "1px solid rgba(13, 21, 40, 0.16)"
                                              : "none",
                                          borderLeft:
                                            tableFields.border_columns &&
                                            cellIndex > 0
                                              ? "1px solid rgba(13, 21, 40, 0.16)"
                                              : "none",
                                          backgroundColor:
                                            tableFields.cell_backgrounds?.[
                                              rowIndex
                                            ]?.[cellIndex] ||
                                            tableFields.row_backgrounds?.[
                                              rowIndex
                                            ] ||
                                            tableFields.column_backgrounds?.[
                                              cellIndex
                                            ] ||
                                            undefined,
                                          padding: "6px",
                                          textAlign: "left",
                                        }}
                                      >
                                        {cell}
                                      </th>
                                    ) : (
                                      <td
                                        key={`preview-cell-${rowIndex}-${cellIndex}`}
                                        style={{
                                          borderTop:
                                            tableFields.border_rows &&
                                            (rowIndex > 0 ||
                                              tableFields.show_column_headers !==
                                                false)
                                              ? "1px solid rgba(13, 21, 40, 0.16)"
                                              : "none",
                                          borderLeft:
                                            tableFields.border_columns &&
                                            cellIndex > 0
                                              ? "1px solid rgba(13, 21, 40, 0.16)"
                                              : "none",
                                          backgroundColor:
                                            tableFields.cell_backgrounds?.[
                                              rowIndex
                                            ]?.[cellIndex] ||
                                            tableFields.row_backgrounds?.[
                                              rowIndex
                                            ] ||
                                            tableFields.column_backgrounds?.[
                                              cellIndex
                                            ] ||
                                            undefined,
                                          padding: "6px",
                                        }}
                                      >
                                        {cell}
                                      </td>
                                    ),
                                  )}
                                </tr>
                              ))}
                            </tbody>
                          </table>
                        </div>
                      </div>
                    );
                  })()
                ) : isImage ? (
                  <>
                    {(() => {
                      const imagePath = String(
                        block.fields?.storage_path ?? block.content ?? "",
                      ).trim();
                      const imageCaption = String(
                        block.fields?.caption ?? "",
                      ).trim();
                      const imageAlt = String(block.fields?.alt ?? "").trim();
                      const sourceNote = String(
                        block.fields?.source_note ??
                          block.fields?.image_request ??
                          "",
                      ).trim();
                      const uploadState = imageUploadState[block.id] ?? {};

                      return (
                        <div
                          style={{
                            border: imagePath
                              ? "1px solid rgba(91, 132, 82, 0.3)"
                              : "1px solid rgba(199, 163, 90, 0.38)",
                            borderRadius: "16px",
                            background: imagePath ? "#f4fff0" : "#fff7e8",
                            boxShadow: "inset 0 1px 0 rgba(255, 255, 255, 0.9)",
                            padding: "14px",
                            display: "grid",
                            gap: "12px",
                          }}
                        >
                          <div>
                            <strong>Obrázek v díle</strong>
                            <p
                              style={{
                                margin: "8px 0 0",
                                fontSize: "14px",
                                opacity: 0.78,
                              }}
                            >
                              Obrázek se ukládá do ARTales Storage a v textu
                              zůstává jako samostatný image blok. Draft lze
                              uložit i bez obrázku; zveřejnění ale prázdný image
                              blok zastaví.
                            </p>
                          </div>

                          <input
                            id={`block-image-upload-${block.id}`}
                            type="file"
                            accept="image/jpeg,image/png,image/webp"
                            onChange={(event) => {
                              void uploadInlineImage(
                                index,
                                event.target.files?.[0] ?? null,
                              );
                              event.currentTarget.value = "";
                            }}
                            style={{ display: "none" }}
                          />

                          <div
                            style={{
                              display: "grid",
                              gridTemplateColumns:
                                "minmax(180px, 280px) minmax(0, 1fr)",
                              gap: "14px",
                              alignItems: "start",
                            }}
                          >
                            <StorageImageDisplay
                              scope="editor"
                              title={
                                imageCaption || sourceNote || "Obrázek v díle"
                              }
                              imagePath={imagePath}
                              alt={imageAlt}
                              caption={imageCaption}
                              variant="editor-preview"
                            />

                            <div style={{ display: "grid", gap: "10px" }}>
                              <div
                                style={{
                                  display: "flex",
                                  gap: "10px",
                                  flexWrap: "wrap",
                                }}
                              >
                                <button
                                  type="button"
                                  disabled={Boolean(uploadState.isUploading)}
                                  onClick={() =>
                                    document
                                      .getElementById(
                                        `block-image-upload-${block.id}`,
                                      )
                                      ?.click()
                                  }
                                  style={{
                                    ...editorButtonStyle,
                                    border: "1px solid #0d1528",
                                    background: uploadState.isUploading
                                      ? "#6b7280"
                                      : "#0d1528",
                                    color: "#fff",
                                    cursor: uploadState.isUploading
                                      ? "wait"
                                      : "pointer",
                                  }}
                                >
                                  {uploadState.isUploading
                                    ? "Nahrávám…"
                                    : imagePath
                                      ? "Nahrát jiný obrázek"
                                      : "Nahrát obrázek"}
                                </button>

                                {imagePath ? (
                                  <button
                                    type="button"
                                    onClick={() => {
                                      const removedPath = imagePath;
                                      updateImageField(
                                        index,
                                        "storage_path",
                                        "",
                                      );
                                      setImageUploadPatch(block.id, {
                                        message:
                                          "Obrázek byl odebrán z bloku. Ulož dílo, aby se změna propsala do databáze.",
                                        error: undefined,
                                      });
                                      void removeUnsavedInlineImage(
                                        removedPath,
                                      );
                                    }}
                                    style={editorButtonStyle}
                                  >
                                    Odebrat z bloku
                                  </button>
                                ) : null}
                              </div>

                              {uploadState.error ? (
                                <p
                                  style={{
                                    margin: 0,
                                    color: "#9f1239",
                                    fontSize: "14px",
                                  }}
                                >
                                  {uploadState.error}
                                </p>
                              ) : null}

                              {uploadState.message ? (
                                <p
                                  style={{
                                    margin: 0,
                                    color: "#166534",
                                    fontSize: "14px",
                                  }}
                                >
                                  {uploadState.message}
                                </p>
                              ) : null}

                              {!imagePath ? (
                                <p
                                  style={{
                                    margin: 0,
                                    color: "#8a4b10",
                                    fontSize: "14px",
                                  }}
                                >
                                  Chybí obrázek. Draft můžeš uložit, ale před
                                  zveřejněním prosím doplň obrázky.
                                </p>
                              ) : null}
                            </div>
                          </div>
                        </div>
                      );
                    })()}

                    <div>
                      <label
                        htmlFor={`block-image-source-note-${block.id}`}
                        style={{
                          display: "block",
                          marginBottom: "6px",
                          fontWeight: 600,
                        }}
                      >
                        Poznámka / původní označení obrázku
                      </label>
                      <input
                        id={`block-image-source-note-${block.id}`}
                        type="text"
                        value={String(
                          block.fields?.source_note ??
                            block.fields?.image_request ??
                            "",
                        )}
                        onChange={(e) => {
                          updateImageField(
                            index,
                            "source_note",
                            e.target.value,
                          );
                          updateImageField(
                            index,
                            "image_request",
                            e.target.value,
                          );
                        }}
                        placeholder="Např. Obrázek 2 – Mapa okolí / místo obrázku z parseru"
                        style={fieldStyle}
                      />
                    </div>

                    <div>
                      <label
                        htmlFor={`block-image-alt-${block.id}`}
                        style={{
                          display: "block",
                          marginBottom: "6px",
                          fontWeight: 600,
                        }}
                      >
                        Alt text
                      </label>
                      <input
                        id={`block-image-alt-${block.id}`}
                        type="text"
                        value={String(block.fields?.alt ?? "")}
                        onChange={(e) =>
                          updateImageField(index, "alt", e.target.value)
                        }
                        placeholder="Krátký věcný popis obrázku"
                        style={fieldStyle}
                      />
                    </div>

                    <div>
                      <label
                        htmlFor={`block-image-caption-${block.id}`}
                        style={{
                          display: "block",
                          marginBottom: "6px",
                          fontWeight: 600,
                        }}
                      >
                        Popisek / kredit
                      </label>
                      <input
                        id={`block-image-caption-${block.id}`}
                        type="text"
                        value={String(block.fields?.caption ?? "")}
                        onChange={(e) =>
                          updateImageField(index, "caption", e.target.value)
                        }
                        placeholder="Nepovinný veřejný popisek nebo kredit"
                        style={fieldStyle}
                      />
                    </div>
                  </>
                ) : (
                  <div>
                    <label
                      htmlFor={`block-content-${block.id}`}
                      style={{
                        display: "block",
                        marginBottom: "6px",
                        fontWeight: 600,
                      }}
                    >
                      Obsah bloku
                    </label>
                    <textarea
                      id={`block-content-${block.id}`}
                      value={block.content}
                      onChange={(e) =>
                        updateBlock(index, { content: e.target.value })
                      }
                      rows={
                        block.type === "poem" ||
                        block.type === "newspaper_article" ||
                        block.type === "preface" ||
                        block.type === "afterword" ||
                        block.type === "acknowledgement"
                          ? 8
                          : isSeparator
                            ? 2
                            : 6
                      }
                      style={{
                        ...fieldStyle,
                        resize: "vertical",
                        whiteSpace: "pre-wrap",
                        textAlign: isSeparator ? "center" : "left",
                      }}
                    />
                    {isSeparator ? (
                      <p
                        style={{
                          margin: "8px 0 0",
                          fontSize: "14px",
                          opacity: 0.72,
                        }}
                      >
                        Výchozí předěl je <strong>* * *</strong>, zarovnaný na
                        střed. Ve čtečce má rozestup 0,2 cm nad i pod.
                      </p>
                    ) : null}
                  </div>
                )}

                <div>
                  <label
                    htmlFor={`block-note-${block.id}`}
                    style={{
                      display: "block",
                      marginBottom: "6px",
                      fontWeight: 600,
                    }}
                  >
                    Interní poznámka k bloku
                  </label>
                  <textarea
                    id={`block-note-${block.id}`}
                    value={block.editor_note ?? ""}
                    onChange={(e) =>
                      updateBlock(index, {
                        editor_note:
                          e.target.value.trim() === "" ? null : e.target.value,
                      })
                    }
                    rows={3}
                    placeholder="Např. sem patří obrázek XY, pro tisk raději na novou stránku…"
                    style={{ ...fieldStyle, resize: "vertical" }}
                  />
                </div>
              </article>
            );
          })}
        </div>

        <aside
          style={{
            border: "1px solid rgba(13, 21, 40, 0.16)",
            borderRadius: "18px",
            background: "#fffdf8",
            boxShadow: "0 12px 30px rgba(13, 21, 40, 0.08)",
            padding: "14px",
            position: "sticky",
            top: "16px",
            maxHeight: "calc(100vh - 32px)",
            overflow: "auto",
          }}
        >
          <h3 style={{ margin: "0 0 10px" }}>Navigace bloků</h3>
          <p style={{ margin: "0 0 12px", fontSize: "13px", opacity: 0.72 }}>
            Klikni na položku a editor otevře daný blok i jeho okolí.
          </p>
          <ol
            style={{
              display: "grid",
              gap: "7px",
              listStyle: "none",
              margin: 0,
              paddingLeft: 0,
            }}
          >
            {blocks.map((block, index) => {
              const isActiveNavigationBlock =
                isLargeWorkMode && index === safeActiveLargeBlockIndex;
              const isVisibleNavigationBlock =
                isLargeWorkMode &&
                index >= visibleStartIndex &&
                index < visibleEndIndex;
              const isOutlineNavigationBlock = isOutlineBlock(block);
              const navigationPreview = getBlockFirstLinePreview(block);

              return (
                <li
                  key={block.id}
                  style={{
                    marginLeft: isOutlineNavigationBlock ? 0 : "14px",
                  }}
                >
                  <button
                    type="button"
                    onClick={() => scrollToBlock(block.id)}
                    style={{
                      width: "100%",
                      background: isActiveNavigationBlock
                        ? "rgba(199, 163, 90, 0.24)"
                        : isVisibleNavigationBlock
                          ? "rgba(199, 163, 90, 0.1)"
                          : isOutlineNavigationBlock
                            ? "#fff7e8"
                            : "transparent",
                      border: 0,
                      borderLeft: isOutlineNavigationBlock
                        ? "4px solid #c7a35a"
                        : "2px solid rgba(13, 21, 40, 0.12)",
                      borderRadius: "8px",
                      color: "#241f19",
                      cursor: "pointer",
                      display: "grid",
                      font: "inherit",
                      gap: "2px",
                      padding: "6px 8px",
                      textAlign: "left",
                    }}
                  >
                    <span
                      style={{
                        fontSize: "12px",
                        fontWeight: isOutlineNavigationBlock ? 800 : 700,
                        letterSpacing: "0.01em",
                        opacity: 0.82,
                      }}
                    >
                      {getBlockNavigationMeta(block, index)}
                      {isActiveNavigationBlock ? " · aktivní" : ""}
                    </span>
                    <span
                      style={{
                        fontSize: isOutlineNavigationBlock ? "13px" : "12px",
                        fontWeight: isOutlineNavigationBlock ? 800 : 500,
                        lineHeight: 1.35,
                        opacity:
                          navigationPreview === "Bez textového náhledu"
                            ? 0.55
                            : 0.9,
                      }}
                    >
                      {navigationPreview}
                    </span>
                  </button>
                </li>
              );
            })}
          </ol>
        </aside>
      </div>

      <div
        style={{
          border: "1px solid rgba(13, 21, 40, 0.14)",
          borderRadius: "18px",
          background: "#fffdf8",
          padding: "14px",
          display: "grid",
          gap: "10px",
        }}
      >
        <strong>Rychlé vložení bloku</strong>
        <div style={{ display: "flex", gap: "9px", flexWrap: "wrap" }}>
          {blockTypeOptions.map((option) => (
            <button
              key={option.value}
              type="button"
              onClick={() => addBlock(option.value)}
              style={{
                ...quickAddButtonStyle,
                border:
                  option.value === "paragraph"
                    ? "1px solid rgba(13, 21, 40, 0.85)"
                    : option.value === "image"
                      ? "1px solid rgba(199, 163, 90, 0.75)"
                      : quickAddButtonStyle.border,
                background:
                  option.value === "paragraph"
                    ? "#0d1528"
                    : option.value === "image"
                      ? "#fff7e8"
                      : quickAddButtonStyle.background,
                color:
                  option.value === "paragraph"
                    ? "#fff"
                    : quickAddButtonStyle.color,
              }}
              title={option.help}
            >
              + {option.label}
            </button>
          ))}
        </div>
      </div>
    </section>
  );
}
