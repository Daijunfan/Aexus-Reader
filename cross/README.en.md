<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus-Reader-cross" />

<h1>Aexus-Reader-cross</h1>

<p><strong>Cross-Platform Deep Reading (macOS &amp; Windows) · 23-Skeleton Canvas 2D Mind Map · Real-Time Markdown/Mermaid Live Code · FSRS v5 Spaced Repetition</strong></p>

<p>
  <a href="README.md">简体中文</a> ·
  <a href="README.en.md"><strong>English</strong></a> ·
  <a href="#installation">Installation</a> ·
  <a href="#key-features">Features</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#cli--ai-agent-automation">CLI &amp; Agent</a> ·
  <a href="#build-from-source">Build from Source</a>
</p>

<p>
  <img src="https://img.shields.io/badge/version-v4.0.0-5b5ce6?style=flat-square" alt="v4.0.0" />
  <img src="https://img.shields.io/badge/macOS-14.0%2B_Apple_Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS" />
  <img src="https://img.shields.io/badge/Windows-10%2F11_x64-0078D6?style=flat-square&logo=windows&logoColor=white" alt="Windows" />
  <img src="https://img.shields.io/badge/Rust-Tauri_v2_%2B_PDFium_%2B_Canvas_2D-f05138?style=flat-square&logo=rust&logoColor=white" alt="Rust + Tauri v2" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-0d9488?style=flat-square" alt="MIT License" /></a>
</p>

<sub>Local library for macOS and Windows · SQLite, PDFium and offline backups · Includes <code>aexus-reader</code> and <code>aexus-mind</code></sub>

</div>

---

## Overview

**Aexus-Reader-cross** is a lightweight, high-performance, local-first study workbench built with **Rust + Tauri v2 + TypeScript / React + Canvas 2D + PDFium**. All heavy workloads—PDFium offscreen tile rasterization, 23-skeleton mind map layout & `.xmind` codecs, SQLite WAL/FTS5 full-text indexing, FSRS v5 & SM-2 scheduling, content-deduplicated local version history, and `.aexusbackup` whole-library backups—run natively in Rust.

## Installation

### macOS (Apple Silicon / Intel)
The Apple Silicon native build is available as `Aexus-Reader-3.12.1-macOS-arm64.dmg` on [v3.12.1](https://github.com/Daijunfan/Aexus-Reader/releases/tag/v3.12.1). To run the macOS build from this branch, install its build dependencies and run `npx tauri build --bundles app`. The build fetches PDFium for the target architecture and places both CLI tools in the application’s `Contents/MacOS/` directory.

### Windows (Windows 10 / 11 x64)

1. Download `Aexus-Reader-cross-Windows-x64-setup.exe` and `SHA256SUMS-Windows-x64.txt` from [v3.12.1](https://github.com/Daijunfan/Aexus-Reader/releases/tag/v3.12.1).
2. Run `Get-FileHash .\Aexus-Reader-cross-Windows-x64-setup.exe -Algorithm SHA256` in PowerShell and compare the result with the Windows checksum file.
3. Run the NSIS installer. The application uses Microsoft Edge WebView2. The installation directory also contains `aexus-reader.exe` and `aexus-mind.exe`. Run them there or add that directory to PATH.

## Key Features

- **Managed Multi-Format Library**: Safe managed copies in `ManagedDocuments/` (permanent deletion never touches original user files), nested folders, tags, recycle bin, and support for PDF, EPUB, Markdown, Office (DOCX/PPTX/XLSX), images, and local audio/video.
- **5 Global Eye-Care Themes**: Light White, Warm Parchment, Eye-Care Green, Soft Gray, and Dark Black—including dark-paper tone mapping that preserves natural color figures.
- **Deep Reading & Annotation**: 16-color highlights (`multiply`/`screen` blending), margin extended notes with KaTeX math, page folding, virtual PDF reorganization, vector blank/dotted/grid/ruled notebooks, multi-layer ink drawing, and native offline OCR (macOS Apple Vision & Windows WinRT OCR).
- **4-Way Split Study Workbench & 23-Skeleton Canvas 2D Mind Map**: High-FPS pure Canvas 2D renderer with all 23 structural skeletons, per-node mixed sub-skeletons, floating Format Inspector, boundaries, summaries, cross-node relationships, and real-time bidirectional Markdown / Mermaid Live Code.
- **FSRS v5 & SM-2 Review Studio**: Progressive cloze (`{{c1::answer::hint}}`), 4-grade real-time interval predictions, side-by-side original PDF source reference, scratchpad handwriting, 365-day review heatmap, and Anki `.apkg` export.
- **Local file formats.** The application stores its library in SQLite and supports local backups, study packages, XMind workbooks and Anki decks.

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
cargo test --workspace
npm run check:brand
npx tauri build
cargo build --release --bin aexus-reader --bin aexus-mind
```

## License & Independent Non-Affiliation Disclaimer

Licensed under the [**MIT License**](LICENSE).

> **Independent Open-Source & Non-Affiliation Disclaimer**: Aexus Reader is an independently developed open-source software project with no affiliation, partnership, sponsorship, or endorsement from any commercial reading, note-taking, mind-mapping, or flashcard software vendors. File extensions such as `.xmind`, `.marginnotes`, `.marginpkg`, and `.apkg` are referenced solely to document local file-format import/export interoperability; all trademarks belong to their respective owners.
