<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus Reader" />

<h1>Aexus Reader</h1>

<p><strong>Native macOS Deep Reading · Multi-Skeleton Mind Mapping · Live Markdown/Mermaid Code · FSRS v5 Spaced Repetition</strong></p>

<p>
  <a href="README.md">简体中文</a> ·
  <a href="README.en.md"><strong>English</strong></a> ·
  <a href="cross/README.en.md">macOS / Windows Cross-Platform Edition</a> ·
  <a href="#one-click-download--install">Download DMG</a> ·
  <a href="#user-guide">User Guide</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#key-features">Features</a> ·
  <a href="#cli--ai-agent-automation">CLI &amp; Agent</a> ·
  <a href="#build-from-source">Build from Source</a>
</p>

<p>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest"><img src="https://img.shields.io/github/v/release/Daijunfan/Aexus-Reader?style=flat-square&color=5b5ce6&label=release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20Apple%20Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift%206-Native%20AppKit%20%2B%20SwiftUI-f05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6 Native" />
  <a href="https://github.com/Daijunfan/Aexus-Reader/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Daijunfan/Aexus-Reader/ci.yml?branch=main&style=flat-square&label=CI" alt="CI Status" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-0d9488?style=flat-square" alt="MIT License" /></a>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases"><img src="https://img.shields.io/github/downloads/Daijunfan/Aexus-Reader/total?style=flat-square&color=2563eb&label=downloads" alt="Downloads" /></a>
</p>

<p>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg">
    <img src="https://img.shields.io/badge/Download_macOS_DMG-Reader.app_(Apple_Silicon)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download macOS DMG" />
  </a>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-cross-Windows-x64-setup.exe">
    <img src="https://img.shields.io/badge/Download_Windows_EXE-Windows_x64_(v4_Cross--Platform)-0078D4?style=for-the-badge&logo=windows11&logoColor=white" alt="Download Windows EXE" />
  </a>
</p>

<sub>100% Local-First · Zero Subscriptions · Pure Swift 6 / AppKit Performance · Dual CLI (<code>aexus-reader</code> &amp; <code>aexus-mind</code>)</sub>

<br /><br />

<img src="Docs/images/hero-study-split.png" alt="Aexus Reader — Split-Screen Study Workspace with Mind Map Canvas and Annotated PDF" width="100%" />

<sub><strong>Split-Screen Deep Study Workspace</strong> — Highlight PDF/EPUB passages directly into draggable, source-linked knowledge cards inside a multi-skeleton mind-map canvas with boundaries, cross-links, and FSRS v5 spaced repetition.</sub>

</div>

---

## Why Aexus Reader?

Deep reading, structured mind mapping, active-recall flashcards, and scriptable AI workflows are usually fragmented across multiple expensive, closed-source subscriptions.

**Aexus Reader** unifies the entire research-to-memory loop in a single **pure native Swift 6 + AppKit + SwiftUI + SQLite WAL/FTS5** macOS application — 100% offline, open-source under MIT, and fast enough for 500-page papers and 5,000-node maps.

| Capability | Fragmented Closed-Source Stack | **Aexus Reader** |
| :--- | :--- | :--- |
| **Native Speed** | Heavy cross-platform wrappers, laggy on large books & maps | **120 fps on 500-page PDFs** · 80-chapter EPUB open in **1.03s** · 2,000-node map layout **p95 2.04 ms** |
| **Mind Mapping** | Basic card graphs lacking polished visual structures | **Native Multi-Skeleton Engine**: 23 skeletons, rainbow branches, summaries, boundaries, relationships, `.xmind` R/W |
| **Bidirectional Code** | Mouse-only canvas; hard for keyboard flow or LLMs to edit | **Live Markdown / Mermaid Code Split**: edit structured text on the left, live canvas syncs on the right |
| **Spaced Repetition** | Basic schedulers or painful manual sync to external apps | **Built-in FSRS v5 & SM-2**, Cloze cards `{{c1::...}}`, recall occlusion, source jump, Anki `.apkg` export |
| **Data Ownership** | Subscriptions, cloud lock-in, opaque proprietary silos | **100% Local-First & MIT**: local SQLite, notebook version history, scheduled APFS-friendly `.aexusbackup` |
| **AI Agent Ready** | Closed GUI with no automation surface | **CLI-First Dual Engine**: `aexus-reader` + `aexus-mind` with JSON output and live Unix-socket IPC |

---

## One-Click Download & Install

- **macOS (Native Swift)**: Download [**`Aexus-Reader-macOS-arm64.dmg`**](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg) (checksums in `SHA256SUMS.txt` on the [Releases page](https://github.com/Daijunfan/Aexus-Reader/releases/latest)).
  - **Requirements**: **Apple Silicon (M1–M4)** and **macOS 14.0 (Sonoma) or later** (Intel Macs or macOS 13 and older will report that the application is not supported on this Mac).
  - Open the DMG and drag **`Reader.app`** into **`Applications`**.
  - **First Launch (macOS Gatekeeper)**: Because this is a free, community-signed open-source build without paid Apple notarization, clear the quarantine attribute once before opening:

```bash
xattr -cr /Applications/Reader.app
```

- **Windows (Cross-Platform Edition, `v4` branch)**: Download [**`Aexus-Reader-cross-Windows-x64-setup.exe`**](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-cross-Windows-x64-setup.exe) and run the installer.

> [!TIP]
> **Optional: Link both built-in CLIs (`aexus-reader` & `aexus-mind`) to your `PATH`**
>
> ```bash
> mkdir -p ~/.local/bin
> ln -sf /Applications/Reader.app/Contents/Resources/bin/aexus-reader ~/.local/bin/aexus-reader
> ln -sf /Applications/Reader.app/Contents/Resources/bin/aexus-mind ~/.local/bin/aexus-mind
> ```

---

## User Guide

Aexus Reader unifies **Import → Deep Reading → Mind Map / Live Code Synthesis → FSRS v5 Review → Versioned Local Backups** in one fast native workflow:

1. **Import & Organize (`⌘O`)**: Drag PDF, EPUB, Markdown, Office/iWork, images, or audio/video files directly into the Library. Organize with nested folders, `#tags`, and 5 harmonized eye-care themes (`≡` top-left menu, including dark-mode original image color preservation).
2. **Deep Reading & Annotation**: Switch between single-page, two-page, EPUB custom typography, and distraction-free immersive/writing modes. Highlight with 16 colors, attach inline/margin Extended Notes, fold secondary sections, reorganize virtual PDF streams across files, or capture text with offline Apple Vision OCR (`⇧⌘O`).
3. **Study Split & Multi-Skeleton Mind Map (`⌘N`)**: Combine related documents into a Study Set for 4-way split reading & mapping. Use **`Sibling` (`Return`)** to add a same-level topic below the current card and **`Subtopic` (`Tab`)** to branch a child node to the right, merge cards (`⌘M`), jump straight back to source coordinates (`⌘L`), and style 23 skeletons via the Inspector (`⌥⌘I`).
4. **Bidirectional Live Code (`Map ⌄` → `Code`)**: Author structured **Markdown** or **Mermaid `mindmap`** on the left while the mind-map canvas syncs live on the right (and vice versa), with full undo/redo, one-click Copy Code / PNG, and lossless `.xmind` / `.mmd` roundtrips.
5. **FSRS v5 Review & Export (`⇧⌘R`)**: Sync cards and progressive clozes (`{{c1::...}}`) into spaced repetition. Press **`Space`** to step-reveal clozes or flip, rate with **`1` Again / `2` Hard / `3` Good / `4` Easy**, cross-check original PDF/mind-map context side-by-side, sketch in the built-in scratchpad, and export cleanly to **Anki `.apkg`** (with MathJax), **`.opkg`**, Markdown, OPML, PNG/SVG, or PDF.
6. **Version History, Backups & Shortcuts (`⌘/`)**: Snapshot & diff-restore notebooks in **Version History**, schedule automatic incremental `.aexusbackup` archives in **Backup & Restore**, jump anywhere with OmniSearch (`⌘K`), and press **`⌘/`** anytime for the full shortcut cheat sheet.

---

## Screenshots

### 1. Live Code · Bidirectional Markdown / Mermaid & Mind Map Canvas

Write structured **Markdown outlines** or **Mermaid diagrams** in the native syntax-highlighted editor (complete with aligned line numbers and `⌘Z / ⇧⌘Z` undo) while the mind-map canvas updates in real time — and vice versa.

<div align="center">
  <img src="Docs/images/livecode-bidirectional-dark.png" alt="Aexus Reader — Live Code Markdown/Mermaid and Dark Mind Map Canvas" width="100%" />
  <sub><em>Bidirectional Live Code (Dark Mode): instant Markdown / Mermaid switching, built-in templates, live sync indicator, and one-click image/code export.</em></sub>
</div>

---

### 2. Multi-Skeleton Infinite Canvas · 23 Skeletons & Floating Inspector

Customize node shapes, strokes, rainbow branches, palettes, and **23 structural skeletons** (Mind Map, Logic Chart, Org Chart, Tree Chart, Brace Map, Fishbone, Timeline, Matrix) in 4-way split layouts.

<div align="center">
  <img src="Docs/images/mindmap-inspector.png" alt="Aexus Reader — Floating Style Inspector in Split View" width="100%" />
  <sub><em>Floating Style Inspector alongside split-screen PDF reading.</em></sub>
</div>

---

### 3. Night Reading Dark Mode · Zero-Glare Paper Adaptation

<div align="center">
  <img src="Docs/images/study-split-dark.png" alt="Aexus Reader — Dark Mode Split Study Workspace" width="100%" />
  <sub><em>Dark Mode Study Split: unified dark chrome, glare-free dark PDF surface, and legible dual-tone highlights.</em></sub>
</div>

---

### 4. Five Eye-Care Reading Themes

Switch seamlessly across **Light · Parchment · Eye-Care Green · Soft Gray · Dark** — harmonized across toolbars, side drawers, PDF pages, and EPUB typography.

<div align="center">
  <img src="Docs/images/themes-5-modes.png" alt="Aexus Reader — Five Eye-Care Reading Themes" width="100%" />
  <sub><em>All five eye-care themes tuned for long-form reading comfort.</em></sub>
</div>

---

### 5. FSRS v5 Review Studio · Cloze Recall & Original Source Pane

<div align="center">
  <img src="Docs/images/review-fsrs.png" alt="Aexus Reader — FSRS v5 Spaced Repetition Review Studio" width="100%" />
  <sub><em>FSRS v5 Review Studio with 4-grade interval previews, side-by-side original PDF verification, and Anki .apkg export.</em></sub>
</div>

---

### 6. Local-First Library · Multi-Format Vault, Version History & Backups

<div align="center">
  <img src="Docs/images/library-home.png" alt="Aexus Reader — Local Library, Folders, Version History, and Backups" width="100%" />
  <sub><em>Library Home: managed copies for PDF/EPUB/Markdown/Media, nested folders & tags, local version history, and full-library backups.</em></sub>
</div>

---

## Key Features

- **Multi-Format Deep Reading**: Native PDF, EPUB (custom font/size/line-spacing/margins/justification), Markdown, Office/iWork, WebArchive, Images, plus **Audio/Video** (`MOV`/`MP4`/`M4V`/`MP3`/`M4A`) with millisecond range clips and video frame excerpts.
- **Extended Notes, Page Folding & Virtual Reorganization**: Inline/margin/collapsed extended note sheets (text, LaTeX, images, ink); collapsible PDF sections with PDF/long-PNG export; cross-document virtual page streams; attached side-by-side notebooks; multi-layer handwriting with recall occlusion; offline Apple Vision OCR.
- **Multi-Skeleton Mind Maps (`MindMapCanvas`)**: 23 skeletons, rainbow branches, boundaries, summaries, cross-links, Pitch & Zen presentation modes, Outliner, Task Board, Live Code (MD/MMD), and native `.xmind` import/export.
- **Spaced Repetition (`ReviewEngine`)**: FSRS v5 & SM-2 schedulers, Cloze deletions, recall masks, review heatmaps, TTS read-aloud, and Anki `.apkg` / OPKG / Markdown / flattened & editable PDF exports.
- **Local-First Durability**: SQLite WAL + FTS5 boolean search (`AND`/`OR`/`NOT`/`NEAR`/`file:`), deduplicated notebook version history with diff preview & rollback, and scheduled `.aexusbackup` full/incremental backups.
- **Migration Friendly**: Import existing `.marginnotes`, `.marginpkg`, `.opkg`, `.xmind`, and `.opml` packages cleanly into managed local storage.

---

## Architecture

```mermaid
flowchart LR
  subgraph Entry["Entry Points"]
    GUI["Reader.app (SwiftUI + AppKit)"]
    CLI1["aexus-reader CLI"]
    CLI2["aexus-mind CLI"]
  end

  subgraph Core["Pure Swift 6 Engines"]
    MC["AexusCore (SQLite WAL · FTS5 · IPC · Backup · Versions)"]
    RE["ReaderEngine (PDFKit · EPUB · Media · Extended Notes · Folds · Ink · OCR)"]
    MM["MindMapEngine & MindMapCanvas (23 Skeletons · Live Code MD/MMD · .xmind)"]
    RV["ReviewEngine (FSRS v5 · SM-2 · Cloze · Anki .apkg · Exporters)"]
  end

  GUI --> MC
  CLI1 --> MC
  CLI2 --> MM
  MC --> RE
  MC --> MM
  MC --> RV
```

---

## CLI & AI Agent Automation

```bash
# Library stats & structured FTS5 full-text search
aexus-reader library stats --json
aexus-reader search 'FSRS AND (memory OR retention)' --json

# Import documents, create study sets, and build mind maps from scripts or AI agents
aexus-reader doc import ~/Papers/attention.pdf --json
aexus-reader study create --title "Transformer Study" --docs <doc-id> --json
aexus-reader mindmap add --studyset <study-id> --title "Scaled Dot-Product Attention" --color 2 --json

# Render Markdown/Mermaid directly into Retina mind-map artwork via aexus-mind
aexus-mind render outline.md --output map.png --theme classic --scale 2

# Local version snapshots & full-library backup
aexus-reader versions save --studyset <study-id> --note "Milestone 1"
aexus-reader backup export --mode full --out ~/Backups/library.aexusbackup
```

See [Docs/CLI_Coverage.md](Docs/CLI_Coverage.md) for the complete command reference.

---

## Build from Source

**Requirements**: macOS 14.0+ runtime (Apple Silicon), Xcode 26+ / Swift 6.2+ to build from source, Python 3.

```bash
git clone https://github.com/Daijunfan/Aexus-Reader.git
cd Aexus-Reader

# Build all products (Reader GUI + aexus-reader + aexus-mind)
swift build

# Run all 1,059 headless automated tests (never steals focus or touches your personal library)
AEXUS_HEADLESS_TEST=1 swift test

# Build Release bundle and install /Applications/Reader.app + CLI symlinks
./Scripts/package_app.sh

# Build distributable macOS DMG installer (dist/Aexus-Reader-macOS-arm64.dmg)
./Scripts/build_dmg.sh
```

---

## Benchmarks (Apple Silicon)

| Workload | Measured Result |
| :--- | :--- |
| **500-page PDF continuous scroll** | **120.0 fps** (240/240 frames) |
| **80-chapter EPUB cold open** | **1.03 s** (**3.7× faster**, `-175 MiB` peak RSS) |
| **2,000-node Mind Map hot layout** | **p95 2.04 ms** (**2.76× faster**) |
| **5,001-node Mind Map warm layout** | **p95 16.9 ms** (cold **38.3 ms**) |
| **5,000-excerpt `.aexusbackup` export** | **114.3 ms** (peak RSS **45.9 MiB**) |
| **Automated test suite** | **1,059 tests · 0 failures** |

---

## Documentation & Aexus Ecosystem

- [Docs/Architecture.md](Docs/Architecture.md) — Module boundaries, repositories, provider registries & snapshot engine
- [Docs/CLI_Coverage.md](Docs/CLI_Coverage.md) — Complete `aexus-reader` & `aexus-mind` CLI specification
- [Docs/MINDMAP_INTEGRATION.md](Docs/MINDMAP_INTEGRATION.md) — Native mind-map workbook engine, extended notes, page folding & backup details
- [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md)

**Aexus Open-Source Suite**: [Aexus Bot](https://github.com/Daijunfan/Aexus-Bot) · [Aexus Code](https://github.com/Daijunfan/Aexus-Code) · [Aexus Note](https://github.com/Daijunfan/Aexus-Note) · **Aexus Reader**

---

## License & Trademark Notice

Released under the [**MIT License**](LICENSE). See [Sources/MindMapCore/LICENSE-MindMap.txt](Sources/MindMapCore/LICENSE-MindMap.txt) for embedded mind-map module notices.

> **Independent Project & Non-Affiliation Disclaimer**: Aexus Reader is an independent open-source project and is not affiliated with, endorsed by, or sponsored by AexusNote, Xmind, Anki, or any other third-party commercial software vendor. File extensions such as `.xmind`, `.marginnotes`, `.marginpkg`, and `.apkg` are mentioned solely to describe factual local file-format interoperability. All third-party trademarks remain the property of their respective owners.
