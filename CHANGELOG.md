# Changelog

## [1.0.2] - 2026-12-12

- Keep PDF source jumps on the intended page and restore EPUB positions within a chapter after layout changes. Media clip selection can be cancelled.
- Align outline selection with keyboard focus and deletion, support subtree clipboard actions, and preserve the active sheet when adding a topic from the CLI.
- Keep large review selections virtualized and apply bulk star and removal operations in a single transaction.
- Return folder contents to the parent when deleting a folder. Restore mixed trash selections and limit permanent deletion to confirmed items.
- Preview changes to bookmarks and annotations, restore deleted study sets, and preserve document version links across backup merges. A replacement backup uses the new library's referenced assets.

## [1.0.1] - 2026-12-12

- Keep reading position in sync on the shelf, including when pinning or moving a document after returning from the reader.
- Render full pages near the viewport, reuse graph geometry during branch animations and limit mounted review rows in large decks.
- Restore folder breadcrumbs, PDF shortcuts, excerpt gestures, outline navigation, comparison layout and card flip behavior from the Swift edition.
- Save versions of individual documents and study sets. Automatic versions are optional. Restoration checks for edits since the preview.
- Separate manual backups from the local schedule and preview merges or replacements before applying them.

## [1.0.0] - 2026-12-11

### Unified Cross-Platform Edition (macOS & Windows)
- Promoted the **Rust + Tauri v2 + TypeScript/React + Canvas 2D + PDFium** cross-platform architecture to the sole `main` branch codebase supporting both **macOS (Apple Silicon, macOS 14.0+)** and **Windows (10/11 x64)**.
- Unified branding as **Aexus Reader** (`com.aexus.reader`) with the crisp pure-black open-book-R emblem on white across macOS `.icns`, Windows `.ico`, DMG volume icon, and repository assets.
- Full local-first feature parity:
  - PDFium offscreen tile rendering & text selection, EPUB typography engine, Markdown/Office/image/media readers, and native offline OCR (macOS Apple Vision & Windows WinRT).
  - 4-way split Study Sets, 23-skeleton Canvas 2D mind map with mixed sub-skeletons, 3-tab floating Format Inspector, and real-time bidirectional Markdown / Mermaid Live Code.
  - FSRS v5 & SM-2 spaced repetition with progressive cloze, source-linked preview, scratchpad, 365-day heatmap, and Anki `.apkg` export.
  - SQLite WAL + FTS5 boolean search, SHA-256 deduplicated notebook version history, `.aexusbackup` whole-library incremental backups, and dual native Rust CLIs (`aexus-reader` & `aexus-mind`).
- Automated GitHub Actions CI and Release pipelines building, smoke-testing, and publishing both **`Aexus-Reader-macOS-arm64.dmg`** and **`Aexus-Reader-Windows-x64-setup.exe`**.

---

> Historical macOS-only Swift builds remain archived under tag [`v3.12.1`](https://github.com/Daijunfan/Aexus-Reader/releases/tag/v3.12.1).
