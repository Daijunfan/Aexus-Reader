# Changelog

All notable changes to **Aexus Reader** are documented in this file.

## [3.12.1] - 2026-12-06

### Highlights
- **Unmistakable Sibling Topic vs. Child Subtopic Controls**: Redesigned `.topic` (vertical stacked sibling pair on a shared spine) and `.subtopic` (horizontal left-parent to right-child branch) vector icons, added explicit **`同级` / `子主题`** labels directly in the embedded Study Mind Map toolbar (`同级主题` / `子主题` in standalone mind-map mode), and enriched hover shortcut hints (`Return` / `Tab`).
- **3-Round Full-Product Visual & CLI Polish (40+ Refinements)**:
  - **Library, Versions & Backups**: Fixed dark-mode scheduled backup frequency picker readability, StudySet info cover overflow, `versions restore` document title rollback, 0px top divider alignment across Versions & Backup, crisp empty selection circles, baseline-aligned grid titles, 0px popover pointer alignment, high-contrast floating multi-select action bar, dark-mode Versions blue selection tint, and live `settings set/reset` IPC sync.
  - **Document Reader (PDF / EPUB / Markdown / Image / VirtualPDF)**: Isolated opaque bottom progress bar (`1-2 / 3` in two-page mode) with zero text overlap, preserved original colors for colorful images in Dark Mode, top safe-area clearance in immersive & writing modes, instant thumbnail drawer rendering, accurate multi-heading TOC highlighting, 0px EPUB appearance popover anchoring, and full 5-theme palette styling for VirtualPDF page reorganization.
  - **Study Split, Mind Map, Live Code & OmniSearch**: Tightened Study toolbar title-to-chevron spacing (`4pt`), kept bottom-right zoom/minimap HUD visible in Live Code with automatic 1440px inspector collapse, 100% lossless `aexus-mind` Mermaid `export -> import -> export` roundtrip, exact Chinese substring highlighting + deduplicated card snippets + smooth bottom scroll fade in OmniSearch & Shortcuts HUD, and full Chinese localization across embedded and standalone mind-map views.
  - **Review Studio, Cloze & Export**: True geometric window-centering of deck progress title (`+0.0pt`), unified rounded-square toolbar active states, multi-line progressive cloze (`hideAllRevealOne`) with preserved newlines, LaTeX-boundary-safe title truncation (no sliced `$$...$$`), unified `重来 / 困难 / 良好 / 简单` rating labels, proximity-grouped stats legend, non-overlapping bottom-right scratchpad bar, Anki `.apkg` decimal & MathJax fixes, and lossless `.opkg` export/import roundtrip.
- **Silent Headless Hard-Lock & 1,059 Passing Tests**: Enforced `.prohibited` activation policy and zero-popup offscreen windows under headless/test execution (`1,059 / 1,059` tests green).

## [3.12.0] - 2026-12-05

### Highlights
- **Initial Public Open-Source Release** under the MIT License with one-click macOS DMG distribution (`Reader.app` + `aexus-reader` + `aexus-mind`).
- **Native macOS Brand & Pure-White `R` Icon**: Clean monochrome full-bleed `R` app icon (`Reader.app`) aligned with the Aexus desktop suite.
- **Native Live Code Bidirectional Editor (Markdown / Mermaid)**: Rebuilt line-number gutter (`MindCodeLineNumberGutterView`) for zero-clipping real-time editing, syntax highlighting across Light & Dark themes, auto-collapsing inspector on split view, and full `⌘Z` / `⇧⌘Z` undo routing.
- **V17 Performance & Stability Milestone**:
  - **3.7× faster large EPUB open** (80-chapter EPUB open time reduced from `3,821 ms` to `1,026 ms`, peak RSS cut by `175 MiB`).
  - **2.76× faster large Mind Map layout** (2,000-node hot p95 reduced from `5.63 ms` to `2.04 ms`).
  - **120 fps smooth 500-page PDF scrolling** (`240/240` frames on ProMotion displays).
  - Hardened duplicate bookmark handling, deep archive import recursion guards, abnormal PDF page geometry handling, and rapid tab-switch jump fidelity.
- **Full-Library Local Backup (`.aexusbackup`) & Scheduled Snapshots**:
  - Supports `full`, `study-documents`, `notes-only`, and `notes-and-history` backup modes, APFS-friendly incremental local backups, `backup inspect`, `restore`, `merge`, `replace`, and scheduled background backups (`manual` / `hourly` / `6h` / `12h` / `daily` / `weekly`).
- **Notebook-Scoped Local Version History**:
  - Manual & idle/return-to-home auto snapshots with deduplicated object storage, diff preview, and safe rollback (`versions save/list/preview/restore/compact`).
- **Deep Reading & Annotation Suite**:
  - Multi-format local reading: PDF, EPUB, Markdown, Office, iWork, WebArchive, Images, Audio (`MP3`/`M4A`/`WAV`), and Video (`MOV`/`MP4`/`M4V`) with millisecond media clips.
  - Extended Notes (inline / margin / collapsed), PDF Page Folding (with PDF & long PNG export), Virtual PDF Page Reorganization, Attached Notebooks, Handwriting Layers, Vision OCR, and 5 Eye-Care Reading Themes.
- **Multi-Skeleton Mind Map Engine (`MindMapCanvas` + `aexus-mind`)**:
  - Multiple structures (Mind Map, Logic Chart, Org Chart, Tree Chart, Fishbone, Timeline, Matrix), rainbow branches, summaries, boundaries, relationships, Pitch/Zen mode, `.xmind` import/export, and standalone `.xmind` editing.
- **FSRS v5 & SM-2 Spaced Repetition Studio**:
  - Cloze deletion cards (`{{c1::...}}`), recall occlusion masks, review history analytics, TTS read-aloud, and Anki `.apkg` / OPKG / Markdown / PDF export.
- **Dual CLI-First Architecture (`aexus-reader` + `aexus-mind`)**:
  - Full scriptable automation for AI Agents and power users with JSON/JSONL output, live IPC bridge, and isolated headless mode.
