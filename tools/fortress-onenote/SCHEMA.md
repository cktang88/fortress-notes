# fortress-onenote manifest — format version 1

`fortress-onenote <input> --out <dir>` writes:

```
<dir>/manifest.json            the manifest described here (UTF-8 JSON)
<dir>/assets/<sha256>.<ext>    every binary referenced by the manifest
```

The manifest is the contract between the converter and the Fortress Python
importer. Rules for evolving it:

- `format` is always `"fortress-onenote-manifest"`, whoever writes it. Apps other than
  this converter and tools/fortress-onenote-graph may write the format too (a "notes
  package", e.g. twitter-bookmarks): Fortress labels their notes as imported from
  `generator.name` instead of from OneNote.
- `format_version` is an integer. It is bumped for any incompatible change
  (renamed/removed field, changed meaning or unit). Importers must refuse a
  version they do not know.
- New optional fields and new enum values (block `type`, mark `type`, layout
  `kind`) may appear without a version bump. Importers must ignore unknown
  fields and treat unknown block types as "unsupported" (keep their text if
  any, report them).
- A field documented as nullable is always present (as `null`); fields marked
  *(omitted when empty)* may be missing.

Additions without a version bump: converter 0.2.0 added block `object_id` /
`element_id` and link `onenote.object_ref` (see *Object ids*); 0.2.1 added
`embed.alt_text` and keeps an equation that is alone in a list item / to-do as
that list item instead of an equation block. Older manifests simply lack them.

Converter 0.3.0 follows Fortress, which supports neither math nor ink: it no
longer emits `math` blocks, `math` marks, `ink` blocks/items or the page's
`ink_text`. An equation is its LaTeX in a `code` block (`language: "latex"`)
or, inline, `$…$` with a `code` mark; ink is skipped and counted
(`counts.ink_skipped`, one warning per page). These removals keep format
version 1: the only importer (Fortress) handles both forms by ignoring the
retired ones as unknown.

Converter 0.3.1 no longer converts equations to LaTeX: a paragraph that is
only an equation is a `code` block with OneNote's plain linear text
(`language: "text"`), an inline equation is plain text in its paragraph (no
`code` mark), and each page with equations gets one warning
(`N equation(s) imported as plain linear text …`).

## Conventions

| Topic | Rule |
|---|---|
| Text offsets | Mark `start`/`end` are **Unicode code points** (Python `str` indices), half-open `[start, end)`, into the block's `text`. Not UTF-16, not bytes. |
| Geometry | OneNote **half-inch units** (`units.geometry = "half_inch"`); `units.px_per_geometry_unit = 48` (CSS px at 96 dpi). `x`/`y` are offsets from the page origin. |
| Times | ISO 8601 UTC with `Z`, e.g. `2025-10-21T11:48:58.891Z`. |
| Colours | `#RRGGBB` upper-case hex, or `null` for automatic/none. |
| GUIDs | `{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}` upper case with braces (page ids, link targets). Compare case-insensitively. |
| File identities | lower-case UUID without braces (`file_identity`). |
| Assets | Referenced by name `<sha256>.<ext>`; look the name up in the top-level `assets` map. Identical content is stored once. Names never derive from file names in the notebook. |
| Untrusted strings | `filename`, `original_name`, titles and all text come from the user's files. Use them for display only, never as paths. |
| Control characters | In block text and page titles, control characters other than tab and line feed (NUL, BEL, ESC, form feed, C1 controls) and the noncharacters U+xFFFE/U+xFFFF are replaced by U+FFFD (one for one, offsets unchanged). Bidirectional controls (U+202A–U+202E, U+2066–U+2069), zero-width characters and very long strings are kept as written: escape text for its destination. |
| Links | `href`, `hyperlink`, embed `url` and `onenote.section_file` are kept exactly as stored and may hold any scheme (`javascript:`, `vbscript:`, `data:`, `file:`, UNC `\\host\share`, `ms-word:` …), multi-kilobyte URLs, and absolute or `..` paths. Allow-list schemes before making them clickable; never open `section_file` as a path (resolve OneNote links by `page_id`/`section_id`). |

## Top level

```jsonc
{
  "format": "fortress-onenote-manifest",
  "format_version": 1,
  "generator": {"name": "fortress-onenote", "version": "0.3.1", "parser": "onenote_parser 2.1"},
  "units": {"text_offsets": "code_points", "geometry": "half_inch", "px_per_geometry_unit": 48.0},
  "input": {"kind": "zip|directory|onetoc2|one|onepkg", "name": "<input base name>"},
  "notebooks": [Notebook],
  "assets": {"<sha256>.<ext>": Asset},
  "report": GlobalReport
}
```

**Asset**: `{"path": "assets/<name>", "sha256": "<hex>", "size": <bytes>, "mime": "image/png", "ext": "png"}`.
The extension comes from content sniffing (images, PDF, …); attachments keep
their own (sanitised) extension.

## Notebook tree

**Notebook**

| field | type | notes |
|---|---|---|
| `id` | string | Unique in this manifest. `file_identity` when known; otherwise `loose:<hash of section identities>` or `notebook:<hash of path>`. Copies get a `~<hash>` suffix. |
| `file_identity` | string \| null | Identity of the `.onetoc2`; stable across rename/move. **Use as the idempotency key.** |
| `name` | string | Folder name of the notebook (OneNote web export and OneDrive name the folder after the notebook), package name for `.onepkg`. |
| `color` | string \| null | |
| `source_kind` | string | `onetoc2`, `onepkg`, or `loose_sections` (`.one` files without a table of contents). |
| `source_path` | string | Notebook folder relative to the input (`/`-separated; `""` = input root); for `.onepkg`, the package file. Files inside a package are reported as `<package>/<path in package>`. |
| `children` | [Entry] | In OneNote's table-of-contents order. |
| `report` | NotebookReport | |

**Entry** is a section group or a section, tagged by `kind`:

- `{"kind": "section_group", "id", "file_identity" (nullable), "name", "path": [..], "children": [Entry]}`
- `{"kind": "section", "id", "file_identity" (nullable), "name", "color", "path": [..], "in_toc": bool, "pages": [Page], "warnings": [Warning]}`

`path` is the display path (`[notebook, group…, section]`). `in_toc` is false
for sections found on disk but not listed in the notebook's table of contents
(OneDrive downloads often ship an empty `.onetoc2`), and for all sections of a
`.onepkg` that has no `.onetoc2`; they are placed by folder and come after
listed entries. Table-of-contents entries are matched to files by name
(ignoring case when there is no exact match). Section groups synthesised from folders have
`file_identity: null`.

## Page

| field | type | notes |
|---|---|---|
| `id` | string | Unique in the manifest; normally equal to `link_target_id`. |
| `link_target_id` | string | Page GUID. Equals the `page-id={…}` of `onenote:` links (verified on samples). **Idempotency key and link-rewrite key.** |
| `title` | string | Whitespace-normalised. |
| `title_derived` | bool | True if the page had no title and `title` is the first text line (or `"Untitled Page"`). |
| `level` | int | 0 = page, 1 = subpage, 2 = sub-subpage. |
| `parent_id` | string \| null | Nearest preceding page with a lower level (subpages only). |
| `order` | int | 0-based position in the section. |
| `created`, `updated` | string | ISO 8601 UTC. `updated` falls back to `created`. |
| `author` | string \| null | |
| `source_path` | [string] | notebook, groups…, section, page title (provenance). |
| `source_url` | string \| null | First "Pasted from <url>" / "Clipped from: url" source found on the page. |
| `height` | number \| null | Page height (geometry units) if stored. |
| `items` | [Item] | Positioned top-level containers, in OneNote's stored order (not reading order). |
| `layout` | [LayoutRow] | Reading order computed from geometry (see below). |
| `stats` | `{"blocks": int, "text_chars": int}` | Including table cells. |
| `kinds` | [string] | *(omitted when none; never written by this converter)* What the page is ("Book", "Restaurant", …: Fortress note kinds, spec.md §2). Other writers of this format (e.g. twitter-bookmarks) set it; Fortress gives the note these kinds and, on a re-import, updates them only while they are still what the last import set. |

The page title and its date/time line are not repeated as blocks.

### Item

Every outline (OneNote "note container") and every free-floating image and
attachment on the page is an item. Ink drawings are not converted (Fortress
does not support ink): they are counted in `report.counts.ink_skipped`.

| field | type | notes |
|---|---|---|
| `id` | string | `i0`, `i1`, … unique within the page. |
| `kind` | string | `outline`, `image`, `file`. |
| `x`, `y` | number \| null | Offset from page origin (geometry units). `null` when OneNote stored none. |
| `width` | number \| null | Declared width: outline max width, picture width. |
| `width_set_by_user` | bool | Outline width was dragged by the user (otherwise it is a max width). |
| `est_width`, `est_height` | number | Estimated rendered size used by the layout algorithm (OneNote never stores heights). |
| `is_background` | bool | Background image ("Set picture as background"). |
| `source_url` | string \| null | Source citation found inside this outline. |
| `blocks` | [Block] | The content. Floating image/file items hold exactly one block (an `embed` replaces the image for video embeds). Empty outlines are dropped. |

### Layout

`layout` is a list of rows, top to bottom. Every item id appears exactly once.

- `{"kind": "item", "item": "i3"}` — the item fills the row.
- `{"kind": "columns", "scattered": bool, "columns": [Column, …]}` — side by side, left to right.
  **Column**: `{"width": <fraction, sums to 1>, "x": <left>, "span": <width in units>, "rows": [LayoutRow]}`.
  Columns nest (a column can stack several items or contain columns).
  `scattered: true` marks a band with more than 4 columns (scattered notes),
  except a grid of 5 columns whose tops are aligned (within 0.5 units);
  importers may stack such columns instead of rendering them side by side.

Algorithm (`src/layout.rs`): sort items by top; sweep into horizontal bands
of transitively overlapping vertical ranges (overlap > 0.15 units, so touching
or slightly overlapping outlines stay separate rows); inside a band, cluster
by horizontal overlap (> 0.1 units) into columns, ordered by x; a band whose
items overlap in both directions is stacked by top; columns are laid out
recursively. Before clustering, *bridges* are set aside: an item that
overlaps (in both directions) two items that are side by side, such as a
picture floating across the gap between two columns, or a wide outline whose estimated height reaches into columns
below it. The rest of the band is laid out without them and each bridge
becomes a row of its own at its top (before rows starting below it). Background images are excluded from banding and emitted as rows
at their own top. Raw `x`/`y`/`width` stay on the items so an importer can
re-run a different heuristic.

## Blocks

Blocks are a **flat list** per outline / table cell. Nesting is expressed by
`indent` (0 = top level; a list item's children have a larger indent), which
maps directly to nested list items or indented paragraphs.

Common fields on every block:

| field | type | notes |
|---|---|---|
| `type` | string | see below |
| `indent` | int | Nesting depth within the outline or cell. |
| `tags` | [Tag] | *(omitted when empty)* Note tags on this paragraph/object. |
| `align` | string | *(omitted when left)* `center` or `right`. |
| `source_url` | string | *(omitted when none)* Source citation of the outline this block belongs to. |
| `object_id` | string | *(omitted when unknown)* OneNote ExGUID of the content node (rich text, table, image, attachment), `{GUID}&N` (see *Object ids*). Stable across edits of the paragraph: **use it as the block's idempotency key.** Unique within a page. |
| `element_id` | string | *(omitted when unknown)* ExGUID of the enclosing outline element (the paragraph); this is what paragraph links (`object-id=`) name. |

Text-bearing blocks (`paragraph`, `heading`, `list_item`, `check_item`,
`quote`) also carry **rich text**: `text` (string, hidden field codes removed,
vertical tab/CR normalised to `\n`) and `marks` (*omitted when empty*).

| `type` | extra fields |
|---|---|
| `paragraph` | rich text; `is_source_citation` *(omitted when false)*: the "Pasted from <url>" line — the importer may hide it and keep `source_url` instead. |
| `heading` | `level` 1–6 (OneNote Heading 1–6 styles); rich text (font family/size marks are not emitted in headings). |
| `list_item` | `list`: ListInfo; rich text. |
| `check_item` | To Do style tag (any checkable tag shape): `checked` bool, `checked_at` (string \| null), `list` (ListInfo \| null); rich text. The tag is also in `tags`. |
| `quote` | OneNote "Quote"/"Citation" style: `variant` `quote` \| `cite`; rich text. |
| `code` | `text` (plain); `language` *(omitted for code)*: `text` for an equation. OneNote "Code" style or all-monospace (Consolas, Courier…) paragraphs; consecutive code paragraphs at the same indent are merged with `\n`. A paragraph that is only an equation is a `code` block with OneNote's plain linear text (structure markers removed, so fractions and powers read flat) and `language: "text"`; it is never merged with code around it. Inline equations stay plain text in their paragraph. Pages with equations get a report warning. |
| `table` | `row_count`, `col_count`, `column_widths` ([number], geometry units), `borders_visible` bool, `rows`: [{`cells`: [{`background`: colour \| null, `blocks`: [Block]}]}]. Cells hold any blocks, including nested tables. OneNote has no merged cells. |
| `image` | `asset` (string \| null), `data_status` (`available` \| `missing` \| `invalid` \| `empty`; see below), `alt_text` (string \| null — usually OneNote's OCR text), `width`/`height` (geometry units \| null), `hyperlink` (string \| null), `is_printout_page` bool, `printout_page_number` (int \| null, as stored; may be 0-based), `is_background` bool, `original_name` (sanitised display name \| null), `original_asset` (string \| null: the original when `asset` is OneNote's browser-friendly fallback picture, e.g. for EMF images or XPS printout pages). |
| `embed` | Online video/iframe: `url`, `thumbnail_asset` (string \| null), `alt_text` (string \| null, alt/OCR text of the poster picture; converter 0.2.1). |
| `file` | Attachment: `asset` (string \| null), `filename` (sanitised display name), `extension` (string \| null), `mime`, `size` (bytes as recorded), `data_status` (`available` \| `missing` \| `invalid` \| `empty`), `media_kind` (`audio` \| `video` \| `other` — OneNote recordings are audio/video), `icon_asset` (string \| null). |

`data_status` of images and attachments, identical in the block and in
`report.missing_data`: `available` — `asset` holds the data; `missing` —
the export does not contain the data (`asset` null); `invalid` — OneNote
marked the data invalid (`asset` null), or, for an image, the bytes are not
a picture format (`asset` then holds the raw bytes as `.bin`); `empty` —
zero bytes (`asset` null).

A PDF/XPS printout appears as a `file` block (the document, when OneNote
kept it) plus `image` blocks with `is_printout_page: true` (one per page, OCR
text in `alt_text`); the page images may sit in the same outline or be
separate floating items stacked below it.
Horizontal rules do not exist in OneNote and are never emitted.

**ListInfo**: `{"ordered": bool, "style": "decimal|upper_roman|lower_roman|upper_alpha|lower_alpha|bullet", "marker": string, "restart": int|null}`.
For ordered lists `marker` is the pattern with `%` for the number (`"%."`,
`"(%)"`, `"Step %:"`; a pattern may repeat `%`); numbering formats other
than roman numerals and letters (e.g. Chinese counting) are reported as
`decimal`. For bullets it is the bullet character (Wingdings bullets are
mapped to Unicode). `restart` is the explicit start number if numbering
restarts.

**Tag** (note tag): `{"label": string, "shape": snake_case icon name (e.g. "blue_check_box", "yellow_star", "no_icon"), "checkable": bool, "completed": bool, "completed_at": string|null, "highlight_color": colour|null, "text_color": colour|null}`.
Labels are what the user sees (localised, custom tags included), as stored:
they may be empty (some writers store none for built-in shapes; then
`report.tags_by_label` counts the tag under its `shape`), very long, contain
markup-like text or trailing spaces. `completed`/`completed_at` are only set
for checkable tags (check boxes): writers also store a completion status on
stars, flags and other non-checkable tags, which is ignored. A paragraph may
carry several tags; each keeps its own definition.

### Marks

`{"start": int, "end": int, "type": …}` plus type-specific fields. Spans of
the same mark are merged; marks may overlap; sorted by `start`.

Marks are the effective character formatting: a text run inherits every
property it does not store itself (bold … subscript, font, size, colour,
highlight) from its paragraph style, so formatting applied to a whole
paragraph appears as marks over the whole text. OneNote's built-in styles
(Normal, Heading 1–6, Page Title, Citation, Quote, Code) are not inherited:
their look is expressed by the block type.

| `type` | fields |
|---|---|
| `bold`, `italic`, `underline`, `strikethrough`, `superscript`, `subscript` | — |
| `highlight` | `color` (text background/highlighter) |
| `color` | `color` (font colour) |
| `font` | `family` — only when not the default `Calibri` |
| `font_size` | `pt` — only when not the default 11 pt |
| `link` | `href` (as stored); `onenote` *(only for OneNote links)*: `{"page_id", "section_id", "object_id", "object_ref", "section_file", "page_title"}` (GUIDs normalised, all nullable; `object_id` is the GUID of `object-id=` alone, `object_ref` the full target `{GUID}&N` when the link carries the counter); `auto: true` *(omitted when false)* when the URL was found in plain text rather than stored as a link. |

**Rewriting OneNote links**: for a link mark with `onenote.page_id`, look up
the page whose `link_target_id` equals it (case-insensitive) — in this
manifest or in earlier imports — and replace the link with an internal
document link. A paragraph link (`object_ref` set) targets the block of that
page whose `element_id` (else `object_id`) equals `object_ref`; a block inside
a table cell stands for its table. Fall back to the page link when no block
matches. Unresolved links (other notebooks) should keep `href` and be listed
in the import report.

### Object ids

OneNote gives every object an extended GUID: a GUID plus a counter `N`. It is
the object's identity in the revision store and survives edits (an edit writes
a new revision of the same object). Paragraph links use it:
`onenote:…&page-id={P}&object-id={GUID}&3C` names the outline element
`{GUID}` / `N = 0x3C`. The manifest writes ExGUIDs in that form:
`{GUID}&N` — upper-case GUID with braces, `&`, `N` in upper-case hexadecimal
without leading zeros. Compare as strings.

The converter takes them from the parser (`id()` of rich text, tables,
images, attachments and outline elements, added by vendor patch P11):

| field | value |
|---|---|
| `object_id` | the content node itself: `RichTextNode` (paragraph, heading, list/check item, quote, code), `TableNode`, `ImageNode`, `EmbeddedFileNode` |
| `element_id` | the outline element (paragraph) whose contents hold that node; omitted for floating images and files, which sit on the page outside any outline |

An id is never given to two blocks of a page (the second embed of one
picture gets none), and a merged code block carries the id of its first
paragraph. Table cells and items have no ids (their blocks do). Sections
inside a `.onepkg` are unpacked first and get ids like any other. Converters
before 0.3.1 matched ids heuristically from the parser's debug dump, so
blocks with ambiguous content had none and some `element_id`s (mostly in
files written by third-party tools) named a neighbouring element; importers
should still fall back to their own keys (e.g. a content hash) when a block
has no `object_id`.

## Reports

**NotebookReport**

```jsonc
{
  "counts": {"section_groups", "sections", "sections_failed", "pages", "subpages", "blocks",
             "paragraphs", "headings", "list_items", "check_items", "code_blocks", "quotes",
             "tables", "images", "printout_pages", "attachments", "attachments_missing",
             "ink_skipped", "embeds", "links_web", "links_onenote", "tags", "column_layouts",
             "text_chars"},
  "tags_by_label": {"To Do": 4, "Important": 1},
  "warnings": [Warning],          // parser warnings and lossy-conversion notes
  "failed_sections": [{"path": [..], "file": "rel/path.one"|null, "reason": "human readable",
                        "hint": "what the user can do", "error": "raw parser error"}],
  "missing_data": [{"page_id", "page_title", "section_path": [..], "kind": "attachment|image",
                     "name": string|null, "data_status": "missing|invalid|empty"}],
  "layout_notes": [{"page_id", "page_title", "message"}]
}
```

`counts.blocks` and the per-type counts include blocks inside table cells.
Failed sections typically are password-protected, OneNote 2007, damaged,
truncated or empty (not synced) files, or sections the table of contents
lists whose file is missing from the export (`error` starts with `table of
contents entry`); their pages are absent from the tree. A section in which
only some pages or objects are damaged is not failed: the damaged parts are
skipped and named in `warnings` (`skipped a damaged …`).

**Warning**: `{"message": string, "page_id": string|null, "page_title": string|null}`.

**GlobalReport**

```jsonc
{
  "export_errors": [{"file": "errors.txt", "text": "…"}],  // OneNote web export failures
  "input_warnings": ["unsafe zip entry rejected (parent directory component): \"../x\""],
  "skipped": ["Notebook/OneNote_RecycleBin/OneNote_DeletedPages.one", "readme.docx"],
  "notebooks": 1, "sections": 4, "sections_failed": 0, "pages": 37,
  "assets": 12, "assets_bytes": 1234567
}
```

## CLI contract

- Exit 0: manifest written (it may still contain failed sections/warnings).
- Exit 1: nothing convertible (e.g. a zip holding only `errors.txt`) or a fatal error; message on stderr.
- Exit 2: usage error.
- On success stdout is one JSON line: `{"manifest": "<path>", "format_version": 1, "notebooks": n, "sections": n, "sections_failed": n, "pages": n, "assets": n}`. Progress goes to stderr (`-q` silences it).
- Zip inputs are extracted to `<dir>/.extracted` and removed afterwards (`--keep-extracted` keeps them).
