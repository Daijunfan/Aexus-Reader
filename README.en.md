<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus Reader" />

<h1>Aexus Reader</h1>

<p><strong>v1.0.27 · Map a paper as you read, collaborate with a built-in AI Agent, and follow any card back to its source.</strong></p>

<p>
  <a href="README.md">简体中文</a> ·
  <a href="README.en.md"><strong>English</strong></a> ·
  <a href="#installation">Installation</a> ·
  <a href="#animated-workflows">Animated Workflows</a> ·
  <a href="#editorial-gallery">Editorial Gallery</a> ·
  <a href="#key-features">Features</a> ·
  <a href="#cli--ai-agent-automation">CLI &amp; Agent</a> ·
  <a href="#build-from-source">Build from Source</a>
</p>

<p>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest"><img src="https://img.shields.io/github/v/release/Daijunfan/Aexus-Reader?style=flat-square&color=5b5ce6&label=release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B_Apple_Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Windows-10%2F11_x64-0078D6?style=flat-square&logo=windows&logoColor=white" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/Rust-Tauri_v2_%2B_PDFium_%2B_Canvas_2D-f05138?style=flat-square&logo=rust&logoColor=white" alt="Rust + Tauri v2 + PDFium + Canvas 2D" />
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

</div>

## Animated Workflows

<table width="100%">
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_toc_to_mindmap.mp4"><img src="Docs/media/workflow_toc_to_mindmap.gif" width="100%" alt="From outline to source · Map two levels, then jump back to page 8." /></a>
      <br /><strong>From outline to source</strong>
      <br /><sub>Map two levels, then jump back to page 8.</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_toc_to_mindmap.mp4">▶ Watch 60fps 1080p Master (MP4)</a>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_smart_excerpt_anchor.mp4"><img src="Docs/media/workflow_smart_excerpt_anchor.gif" width="100%" alt="Excerpts that follow your edits · Move a card and the next excerpt follows." /></a>
      <br /><strong>Excerpts that follow your edits</strong>
      <br /><sub>Move a card and the next excerpt follows.</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_smart_excerpt_anchor.mp4">▶ Watch 60fps 1080p Master (MP4)</a>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_mixed_skeletons_livecode.mp4"><img src="Docs/media/workflow_mixed_skeletons_livecode.gif" width="100%" alt="Six layouts on one canvas · Type a formula and watch its branch grow." /></a>
      <br /><strong>Six layouts on one canvas</strong>
      <br /><sub>Type a formula and watch its branch grow.</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_mixed_skeletons_livecode.mp4">▶ Watch 60fps 1080p Master (MP4)</a>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_fsrs_and_native_drag.mp4"><img src="Docs/media/workflow_fsrs_and_native_drag.gif" width="100%" alt="Recall and share · Check the source and drag the PDF to AI." /></a>
      <br /><strong>Recall and share</strong>
      <br /><sub>Check the source and drag the PDF to AI.</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_fsrs_and_native_drag.mp4">▶ Watch 60fps 1080p Master (MP4)</a>
    </td>
  </tr>
</table>

## Editorial Gallery

<table width="100%">
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/hero_manifesto.webp"><img src="Docs/images/hero_manifesto.webp" width="100%" alt="Reading in context · A 32-page paper beside 56 nodes" /></a>
      <br /><strong>Reading in context</strong>
      <br /><sub>A 32-page paper beside 56 nodes</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/obsidian_keynote.webp"><img src="Docs/images/obsidian_keynote.webp" width="100%" alt="After dark · Three views of Raft consensus" /></a>
      <br /><strong>After dark</strong>
      <br /><sub>Three views of Raft consensus</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/mindmap_skeletons.webp"><img src="Docs/images/mindmap_skeletons.webp" width="100%" alt="Mixed layouts · Six structures on one canvas" /></a>
      <br /><strong>Mixed layouts</strong>
      <br /><sub>Six structures on one canvas</sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/toc_to_mindmap.webp"><img src="Docs/images/toc_to_mindmap.webp" width="100%" alt="From outline to map · Two levels become 47 nodes" /></a>
      <br /><strong>From outline to map</strong>
      <br /><sub>Two levels become 47 nodes</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/global_split_toggle.webp"><img src="Docs/images/global_split_toggle.webp" width="100%" alt="Excerpt placement · Switch between sibling and child" /></a>
      <br /><strong>Excerpt placement</strong>
      <br /><sub>Switch between sibling and child</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/lasso_and_shapes.webp"><img src="Docs/images/lasso_and_shapes.webp" width="100%" alt="Freehand lasso · Trace a molecular structure" /></a>
      <br /><strong>Freehand lasso</strong>
      <br /><sub>Trace a molecular structure</sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/fsrs_v5_forgetting_curve.webp"><img src="Docs/images/fsrs_v5_forgetting_curve.webp" width="100%" alt="FSRS v5 · A year in review, two weeks ahead" /></a>
      <br /><strong>FSRS v5</strong>
      <br /><sub>A year in review, two weeks ahead</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/outbound_native_drag.webp"><img src="Docs/images/outbound_native_drag.webp" width="100%" alt="Drag from the library · Drop a PDF into a conversation" /></a>
      <br /><strong>Drag from the library</strong>
      <br /><sub>Drop a PDF into a conversation</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/finale_collector.webp"><img src="Docs/images/finale_collector.webp" width="100%" alt="Aexus Reader · Read, connect and review locally" /></a>
      <br /><strong>Aexus Reader</strong>
      <br /><sub>Read, connect and review locally</sub>
    </td>
  </tr>
</table>

## Overview

Start a GPU inference paper with a map of its chapters. Place a FlashAttention diagram beside the formula it explains. Days later, when a review card asks what the formula assumes, jump straight to the passage you marked.

**Aexus Reader** keeps the reader, map, outline and review cards in one study set. Documents, annotations and review history stay on your machine, so search and review work offline.

## Installation

### macOS 14.0+ · Apple Silicon

Download the [macOS disk image](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg) and verify its [SHA-256 checksum](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/SHA256SUMS-macOS-arm64.txt). Open the DMG and drag **Aexus Reader.app** into **Applications**.

If macOS cannot verify the developer, check the source and checksum first. Only for a trusted copy, the following command clears the app’s extended attributes, including quarantine.

```bash
xattr -cr "/Applications/Aexus Reader.app"
```

### Windows 10 / 11 · x64

Download the [Windows installer](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-Windows-x64-setup.exe), verify its [SHA-256 checksum](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/SHA256SUMS-Windows-x64.txt) and run it. The desktop app uses Microsoft Edge WebView2 and includes PDFium and both command-line tools.

## Key Features

### Turn a table of contents into a reading plan

In a PDF, EPUB or Markdown document, build a mind map from the first level, the first two or three levels, or the entire outline. In the example above, filtering 148 entries to two levels gives 46 chapter nodes and a single book root. Select a chapter to jump to its source. Undo the import to try another depth.

Place the document on either side of the map or stack the panes vertically. Choose white, warm paper, sage, soft gray or dark mode. Adjust EPUB type and line spacing, read tiled PDFs with PDFium, write in the margins and run OCR offline.

### Choose where excerpts land

- Select text with the classic arrow pointer (`MousePointer2`) or trace a figure with the freehand lasso. Highlights adapt all 16 colors to the current theme. Margin notes support Markdown and KaTeX.
- Click the main half of the global **Sibling ↔ Child** control to switch modes. Open the chevron for root branches and floating topics. Siblings stay level. Child mode keeps the parent selected.
- Drag a card onto a different branch. The next sibling lands beside the moved card because the map remembers its new location. Select another topic to change the anchor.

### Edit the map or its code

Mix **23 layouts** by branch on a single Canvas 2D map. Combine mind maps, logic charts, brackets, organization charts, trees, timelines, fishbones, matrices and tree tables. Group related findings with boundaries, summarize them with braces and connect dependencies across branches. **Live Code** updates the canvas as you edit Markdown or Mermaid and rewrites the structure when you move a node.

### Review beside the evidence

Make progressive cloze cards with `{{c1::term::hint}}`. Work out an answer on the scratchpad, then reveal it alongside the original passage. **FSRS v5** or **SM-2** schedules the next review from your rating. A 365-day heatmap shows past activity and a 14-day forecast shows the workload ahead. Export cards to Anki as `.apkg`.

### Built-In CLI-Powered AI Agent Sidebar (`⌘J` / `Ctrl+J`)

- Toggle the right-hand AI sidebar anywhere across the Library, Document Reader, and Study Set with `⌘J` (macOS) or `Ctrl+J` (Windows). Messages automatically include your active document, page number, pinned selection, and selected mind-map nodes.
- Runs directly on your local **Claude Code, Codex CLI, Antigravity (`agy`), DeepSeek Harness (`dsh`), Pi, Cline, Kilo Code**, or custom CLI profiles with live streaming, tool execution cards, multi-session switching, and clickable deep-links back to pages and map nodes.
- Full permissions by default, with optional **deterministic page-range & capability policies** (`allowOnly` / `deny` page intervals and per-capability toggles for read, excerpt, outline, mindmap, and studyset) enforced at the Rust broker boundary, plus automatic live UI refresh on every Agent edit.

### Keep a local library

- Set Aexus Reader as the default app for PDF, EPUB and Markdown. Drag files directly to Finder, Mail, QQ, WeChat or an AI chat in Chrome that accepts attachments. Check that a document is suitable for sharing before handing it to another app.
- Press `⌘K` or `Ctrl+K` for SQLite FTS5 full-text search. The library uses SQLite WAL, supports previews before restoring a version and backs up to a single `.aexusbackup` archive.
- Open **Settings → Software update** to check for a release. One click downloads the signed update and installs it silently in place, preserving notes, maps and review history.

## System Architecture

```mermaid
flowchart TD
  Desktop["Tauri v2 · React · Canvas 2D"] --> Core["aexus-core · Rust"]
  Reader["aexus-reader CLI"] --> Core
  Core --> Library["SQLite WAL · FTS5 · .aexusbackup"]
  Core --> Pages["PDFium · EPUB · OCR"]
  Core --> Maps["aexus-mind · Live Code"]
  Core --> Review["aexus-review · FSRS v5 · SM-2"]
  Mind["aexus-mind CLI"] --> Maps
```

## CLI & AI Agent Automation

On macOS, link both tools into a directory on your `PATH`. On Windows, add the installation directory to `PATH`.

```bash
mkdir -p ~/.local/bin
ln -sf "/Applications/Aexus Reader.app/Contents/MacOS/aexus-reader" ~/.local/bin/aexus-reader
ln -sf "/Applications/Aexus Reader.app/Contents/MacOS/aexus-mind" ~/.local/bin/aexus-mind
```

A local agent can use library statistics, matches and due cards to draft a review plan. These commands return structured data with `--json`. The last one lists the available map layouts.

```bash
aexus-reader library stats --json
aexus-reader search "GPU AND Cache" --json
aexus-reader review due --json
aexus-mind skeletons --details --json
```

## Build from Source

CI uses Node.js 22 and Rust 1.95.0. Install Xcode Command Line Tools on macOS or the Visual Studio desktop C++ workload and WebView2 on Windows.

```bash
npm ci
npm run fetch-pdfium
npm run check:brand
npm run check:contracts:full
npm run build
cargo test --workspace --locked
```

Run `npx tauri dev` for local development. Choose the packaging command for your platform.

```bash
npx tauri build --bundles dmg    # macOS
npx tauri build --bundles nsis   # Windows
```

## License & Independent Non-Affiliation Disclaimer

Licensed under the [**MIT License**](LICENSE).

> **Independent Open-Source & Non-Affiliation Disclaimer**: Aexus Reader is an independently developed open-source software project with no affiliation, partnership, sponsorship, or endorsement from any commercial reading, note-taking, mind-mapping, or flashcard software vendors. File extensions such as `.xmind`, `.marginnotes`, `.marginpkg`, and `.apkg` are referenced solely to document local file-format import/export interoperability; all trademarks belong to their respective owners.
