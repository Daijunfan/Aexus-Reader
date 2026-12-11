<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus Reader" />

<h1>Aexus Reader</h1>

<p><strong>Cross-Platform Deep Reading (macOS &amp; Windows) · 23-Skeleton Canvas 2D Mind Map · Real-Time Markdown/Mermaid Live Code · FSRS v5 Spaced Repetition</strong></p>

<p>
  <a href="README.md">简体中文</a> ·
  <a href="README.en.md"><strong>English</strong></a> ·
  <a href="#installation">Installation</a> ·
  <a href="#key-features">Features</a> ·
  <a href="#cli--ai-agent-automation">CLI &amp; Agent</a> ·
  <a href="#build-from-source">Build from Source</a>
</p>

<p>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest"><img src="https://img.shields.io/github/v/release/Daijunfan/Aexus-Reader?style=flat-square&color=5b5ce6&label=release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B_Apple_Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Windows-10%2F11_x64-0078D6?style=flat-square&logo=windows&logoColor=white" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/Rust-Tauri_v2_%2B_PDFium_%2B_Canvas_2D-f05138?style=flat-square&logo=rust&logoColor=white" alt="Rust + Tauri v2" />
  <a href="https://github.com/Daijunfan/Aexus-Reader/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Daijunfan/Aexus-Reader/ci.yml?branch=main&style=flat-square&label=CI" alt="CI Status" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-0d9488?style=flat-square" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg">
    <img src="https://img.shields.io/badge/Download_macOS_DMG-Apple_Silicon-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download macOS DMG" />
  </a>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-Windows-x64-setup.exe">
    <img src="https://img.shields.io/badge/Download_Windows_EXE-Windows_x64-0078D4?style=for-the-badge&logo=windows11&logoColor=white" alt="Download Windows EXE" />
  </a>
</p>

<sub>100% Local-First · Unified Rust Core for macOS &amp; Windows · SQLite, PDFium &amp; Offline Backups · Dual CLI (<code>aexus-reader</code> &amp; <code>aexus-mind</code>)</sub>

<br /><br />

<img src="Docs/images/hero-study-split.png" alt="Aexus Reader — Cross-Platform Study Workbench" width="100%" />

</div>

---

## Overview

**Aexus Reader** is a lightweight, high-performance, local-first study workbench built with **Rust + Tauri v2 + TypeScript / React + Canvas 2D + PDFium** for both **macOS** and **Windows**. All heavy workloads—PDFium offscreen tile rasterization, 23-skeleton mind map layout & `.xmind` codecs, SQLite WAL/FTS5 full-text indexing, FSRS v5 & SM-2 scheduling, content-deduplicated local version history, and `.aexusbackup` whole-library backups—run natively in Rust.

## Installation

### macOS (Apple Silicon M1–M4, macOS 14.0+)

1. Download [**`Aexus-Reader-macOS-arm64.dmg`**](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg) (checksums in `SHA256SUMS.txt` on the [Releases page](https://github.com/Daijunfan/Aexus-Reader/releases/latest)).
2. Open the DMG and drag **`Aexus Reader.app`** into **`Applications`**.
3. **First Launch (macOS Gatekeeper)**: Because this is a free, community-signed open-source build without paid Apple notarization, clear the quarantine attribute once before opening:

```bash
xattr -cr "/Applications/Aexus Reader.app"
```

### Windows (Windows 10 / 11 x64)

1. Download [**`Aexus-Reader-Windows-x64-setup.exe`**](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-Windows-x64-setup.exe) (checksums in `SHA256SUMS-Windows-x64.txt` on the [Releases page](https://github.com/Daijunfan/Aexus-Reader/releases/latest)).
2. Run the NSIS installer (uses Microsoft Edge WebView2).
3. The installation directory also bundles `aexus-reader.exe`, `aexus-mind.exe`, and `pdfium.dll` ready for terminal or agent automation.

## Key Features

- **Managed Multi-Format Library**: Safe managed copies in `ManagedDocuments/` (permanent deletion never touches original user files), nested folders, tags, recycle bin, and support for PDF, EPUB, Markdown, Office (DOCX/PPTX/XLSX), images, and local audio/video.
- **5 Global Eye-Care Themes**: Light White, Warm Parchment, Eye-Care Green, Soft Gray, and Dark Black—including dark-paper tone mapping that preserves natural color figures.
- **Deep Reading & Annotation**: 16-color highlights (`multiply`/`screen` blending), margin extended notes with KaTeX math, page folding, virtual PDF reorganization, vector blank/dotted/grid/ruled notebooks, multi-layer ink drawing, and native offline OCR (macOS Apple Vision & Windows WinRT OCR).
- **4-Way Split Study Workbench & 23-Skeleton Canvas 2D Mind Map**: High-FPS pure Canvas 2D renderer with all 23 structural skeletons, per-node mixed sub-skeletons, floating Format Inspector, boundaries, summaries, cross-node relationships, and real-time bidirectional Markdown / Mermaid Live Code.
- **FSRS v5 & SM-2 Review Studio**: Progressive cloze (`{{c1::answer::hint}}`), 4-grade real-time interval predictions, side-by-side original PDF source reference, scratchpad handwriting, 365-day review heatmap, and Anki `.apkg` export.
- **Local File Formats**: SQLite WAL/FTS5 library, `.aexusbackup` whole-library archives, `.opkg` study packages, `.xmind` workbooks, and `.apkg` Anki decks.

## CLI & AI Agent Automation

```bash
aexus-reader library stats --json
aexus-reader search 'FSRS AND (memory OR retention)' --json
aexus-reader doc import ./paper.pdf --json
aexus-reader backup export --mode full --out ./library.aexusbackup
aexus-mind skeletons --json
aexus-mind render outline.md --output map.svg --skeleton tree
```

## Build from Source

```bash
npm install
npm run fetch-pdfium
npm run check:brand
npm run check:contracts:full
cargo test --workspace --locked
npx tauri build --bundles dmg   # macOS
npx tauri build --bundles nsis  # Windows
```

## License & Independent Non-Affiliation Disclaimer

Licensed under the [**MIT License**](LICENSE).

> **Independent Open-Source & Non-Affiliation Disclaimer**: Aexus Reader is an independently developed open-source software project with no affiliation, partnership, sponsorship, or endorsement from any commercial reading, note-taking, mind-mapping, or flashcard software vendors. File extensions such as `.xmind`, `.marginnotes`, `.marginpkg`, and `.apkg` are referenced solely to document local file-format import/export interoperability; all trademarks belong to their respective owners.
