# Changelog

All notable changes to **Aexus Reader** are documented in this file.

## [3.12.0] - 2026-12-05

### Highlights
- **Initial Public Open-Source Release** under the MIT License with one-click macOS DMG distribution (`Reader.app` + `aexus-margin` + `aexus-xmind`).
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
- **XMind-Style Mind Map Engine (`XmindCanvas` + `aexus-xmind`)**:
  - Multiple structures (Mind Map, Logic Chart, Org Chart, Tree Chart, Fishbone, Timeline, Matrix), rainbow branches, summaries, boundaries, relationships, Pitch/Zen mode, `.xmind` import/export, and standalone `.xmind` editing.
- **FSRS v5 & SM-2 Spaced Repetition Studio**:
  - Cloze deletion cards (`{{c1::...}}`), recall occlusion masks, review history analytics, TTS read-aloud, and Anki `.apkg` / OPKG / Markdown / PDF export.
- **Dual CLI-First Architecture (`aexus-margin` + `aexus-xmind`)**:
  - Full scriptable automation for AI Agents and power users with JSON/JSONL output, live IPC bridge, and isolated headless mode.
