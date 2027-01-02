<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus Reader" />

<h1>Aexus Reader</h1>

<p><strong>v1.0.28 · 从一篇论文到一张脑图，内置全能 AI Agent 协作，再从每张卡片回到原文。</strong></p>

<p>
  <a href="README.md"><strong>简体中文</strong></a> ·
  <a href="README.en.md">English</a> ·
  <a href="#一键下载与安装">下载与安装</a> ·
  <a href="#动画演示">动画演示</a> ·
  <a href="#产品画廊">产品画廊</a> ·
  <a href="#核心特性">核心特性</a> ·
  <a href="#cli-与-ai-agent-自动化">CLI &amp; Agent</a> ·
  <a href="#从源码构建">源码构建</a>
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
    <img src="https://img.shields.io/badge/%E4%B8%80%E9%94%AE%E4%B8%8B%E8%BD%BD_macOS_DMG-Apple_Silicon-000000?style=for-the-badge&logo=apple&logoColor=white" alt="一键下载 macOS DMG" />
  </a>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-Windows-x64-setup.exe">
    <img src="https://img.shields.io/badge/%E4%B8%80%E9%94%AE%E4%B8%8B%E8%BD%BD_Windows_EXE-Windows_x64-0078D4?style=for-the-badge&logo=windows11&logoColor=white" alt="一键下载 Windows EXE" />
  </a>
</p>

</div>

## 动画演示

<table width="100%">
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_toc_to_mindmap.mp4"><img src="Docs/media/workflow_toc_to_mindmap.gif" width="100%" alt="目录一键成图 × 双向跳源 · 从 148 条目录选出两级，点节点回到第 8 页" /></a>
      <br /><strong>目录一键成图 × 双向跳源</strong>
      <br /><sub>从 148 条目录选出两级，点节点回到第 8 页</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_toc_to_mindmap.mp4">▶ 观看 60fps 1080p 高清完整版 (MP4)</a>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_smart_excerpt_anchor.mp4"><img src="Docs/media/workflow_smart_excerpt_anchor.gif" width="100%" alt="并列摘录 × 拖动改归属 · 拖动一张卡片，下一条摘录跟随新位置" /></a>
      <br /><strong>并列摘录 × 拖动改归属</strong>
      <br /><sub>拖动一张卡片，下一条摘录跟随新位置</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_smart_excerpt_anchor.mp4">▶ 观看 60fps 1080p 高清完整版 (MP4)</a>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_mixed_skeletons_livecode.mp4"><img src="Docs/media/workflow_mixed_skeletons_livecode.gif" width="100%" alt="六种骨架 × 实时代码 · 在 Markdown 中写下公式，看分支随之展开" /></a>
      <br /><strong>六种骨架 × 实时代码</strong>
      <br /><sub>在 Markdown 中写下公式，看分支随之展开</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_mixed_skeletons_livecode.mp4">▶ 观看 60fps 1080p 高清完整版 (MP4)</a>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_fsrs_and_native_drag.mp4"><img src="Docs/media/workflow_fsrs_and_native_drag.gif" width="100%" alt="间隔复习 × 原生拖拽 · 揭晓答案，对照原文，再把论文拖给 AI" /></a>
      <br /><strong>间隔复习 × 原生拖拽</strong>
      <br /><sub>揭晓答案，对照原文，再把论文拖给 AI</sub>
      <br /><a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/workflow_fsrs_and_native_drag.mp4">▶ 观看 60fps 1080p 高清完整版 (MP4)</a>
    </td>
  </tr>
</table>

## 产品画廊

<table width="100%">
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/hero_manifesto.webp"><img src="Docs/images/hero_manifesto.webp" width="100%" alt="分屏精读 · 32 页 GPU 论文与 56 个节点" /></a>
      <br /><strong>分屏精读</strong>
      <br /><sub>32 页 GPU 论文与 56 个节点</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/obsidian_keynote.webp"><img src="Docs/images/obsidian_keynote.webp" width="100%" alt="暗夜工作台 · 从三个视角读懂 Raft 共识" /></a>
      <br /><strong>暗夜工作台</strong>
      <br /><sub>从三个视角读懂 Raft 共识</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/mindmap_skeletons.webp"><img src="Docs/images/mindmap_skeletons.webp" width="100%" alt="混合骨架 · 六种结构共用一张画布" /></a>
      <br /><strong>混合骨架</strong>
      <br /><sub>六种结构共用一张画布</sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/toc_to_mindmap.webp"><img src="Docs/images/toc_to_mindmap.webp" width="100%" alt="从目录到脑图 · 两级目录生成 47 个节点" /></a>
      <br /><strong>从目录到脑图</strong>
      <br /><sub>两级目录生成 47 个节点</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/global_split_toggle.webp"><img src="Docs/images/global_split_toggle.webp" width="100%" alt="摘录归位 · 一键切换并列与子级" /></a>
      <br /><strong>摘录归位</strong>
      <br /><sub>一键切换并列与子级</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/lasso_and_shapes.webp"><img src="Docs/images/lasso_and_shapes.webp" width="100%" alt="自由套索 · 沿分子轮廓摘录结构图" /></a>
      <br /><strong>自由套索</strong>
      <br /><sub>沿分子轮廓摘录结构图</sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/fsrs_v5_forgetting_curve.webp"><img src="Docs/images/fsrs_v5_forgetting_curve.webp" width="100%" alt="记忆曲线 · 回看一年，预览未来两周" /></a>
      <br /><strong>记忆曲线</strong>
      <br /><sub>回看一年，预览未来两周</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/outbound_native_drag.webp"><img src="Docs/images/outbound_native_drag.webp" width="100%" alt="原生拖拽 · 从书库把 PDF 拖入对话框" /></a>
      <br /><strong>原生拖拽</strong>
      <br /><sub>从书库把 PDF 拖入对话框</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <a href="Docs/images/finale_collector.webp"><img src="Docs/images/finale_collector.webp" width="100%" alt="Aexus Reader · 在本地阅读、整理、复习" /></a>
      <br /><strong>Aexus Reader</strong>
      <br /><sub>在本地阅读、整理、复习</sub>
    </td>
  </tr>
</table>

## 为什么选择 Aexus Reader？

读一篇 GPU 推理论文时，先用目录搭起章节框架，再把 FlashAttention 的分块图和公式放到同一分支。几天后复习时，如果忘了公式的假设，点卡片就能回到论文里当时标出的那一段。

**Aexus Reader** 把阅读器、脑图、大纲和复习卡放在同一个学习集里。文档、批注和复习记录保存在本机，离线也能检索和复习。

## 一键下载与安装

### macOS 14.0+ · Apple Silicon

下载 [macOS 安装包](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg)，对照 [SHA-256 校验值](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/SHA256SUMS-macOS-arm64.txt) 核验文件。打开 DMG，把 **Aexus Reader.app** 拖入「应用程序」。

若首次启动时系统提示无法验证开发者，请先确认下载来源并核对校验值。仅在信任该副本后，才可用以下命令清除应用的扩展属性（包括隔离标记）。

```bash
xattr -cr "/Applications/Aexus Reader.app"
```

### Windows 10 / 11 · x64

下载 [Windows 安装程序](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-Windows-x64-setup.exe)，核对 [SHA-256 校验值](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/SHA256SUMS-Windows-x64.txt) 后运行。桌面端使用 Microsoft Edge WebView2，安装目录包含 PDFium 和两套命令行工具。

## 核心特性

### 把目录变成可回查的阅读提纲

打开 PDF、EPUB 或 Markdown，在「目录导图」中选仅 1 级、前 2 级、前 3 级或全部层级。以 148 条目录为例，保留前两级会得到 46 个章节节点和 1 个书名根节点。点章节跳到原文，层级选多了可以撤销生成操作。

左右或上下分屏都能交换文档和脑图的位置。白色、暖纸、护眼绿、柔灰与暗黑五种主题适合不同光照。EPUB 可调字体和行距，PDF 使用 PDFium 分块渲染，并支持手写批注和离线 OCR。

### 让摘录落在想要的位置

- 用经典箭头指针（`MousePointer2`）划词，或用自由套索沿插图轮廓截取图形。16 色高亮会随主题调整，页边笔记支持 Markdown 和 KaTeX。
- 点分体按钮主区切换 **全局并列 ↔ 全局子级**，点箭头可选全局根分支或全局浮动。并列模式下，连续摘录排在同一层。子级模式保留父节点焦点。
- 把一张卡拖到另一分支，系统会记住它的新位置。下一条并列摘录就落在这张卡旁边。点其他节点可重新指定锚点。

### 在画布和代码间切换

同一张 Canvas 2D 脑图可按分支混排 **23 种骨架**，覆盖思维导图、逻辑图、括号图、组织架构、树状图、时间轴、鱼骨图、矩阵和树型表格。用外框归组，用概要括号归纳结论，用跨节点连线标出依赖。**Live Code** 支持 Markdown 和 Mermaid 双向同步，改代码会更新画布，拖动节点也会回写结构。

### 在原文旁复习

用 `{{c1::关键词::提示}}` 制作渐进式挖空卡。先在草稿纸演算，再揭晓答案并与原文并排核对。**FSRS v5** 或 **SM-2** 根据四档评分调整间隔。365 天热力图记录学习节奏，14 天预报显示待复习量。卡片可导出为 Anki `.apkg`。

### 内置全能 AI Agent 右侧栏（`⌘J` / `Ctrl+J`）

- 按 `⌘J`（macOS）或 `Ctrl+J`（Windows）随时在书库、文档阅读器与学习集里呼出 AI 侧栏，发消息自动感知当前文档、页码、选中原文与脑图节点。
- 原生驱动本地安装的 **Claude Code、Codex CLI、Antigravity (`agy`)、DeepSeek Harness (`dsh`)、Pi、Cline、Kilo Code** 及自定义 CLI 引擎，支持流式推理/工具卡片、多会话切换与点击深链直达原文/脑图。
- 默认最高权限，可随时切换**细粒度页码与能力权限**（仅允许/禁止特定页码范围、按需开关读取/摘录/目录/脑图/学习集），由本地 Rust 代理层确定性拦截越权操作；Agent 生成目录、摘录、脑图、批注、复习卡后界面实时同步刷新。

### 在本机管理文献

- 可在系统中将 Aexus Reader 设为 PDF、EPUB 和 Markdown 的默认打开方式。直接从书库拖出文件，放进 Finder、邮件、QQ、微信或 Chrome 中支持附件的 AI 对话框。把文件交给外部应用前，请确认文档适合分享。
- 按 `⌘K` 或 `Ctrl+K` 用 SQLite FTS5 搜索全文。SQLite WAL 支持本地读写，版本历史提供恢复预览，`.aexusbackup` 可备份整个资料库。
- 在「设置 → 软件更新」检查新版本，一键下载签名包并静默安装，保留本地笔记、脑图与复习进度。

## 系统架构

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

## CLI 与 AI Agent 自动化

macOS 可把两个工具链接到已在 `PATH` 中的目录。Windows 可把安装目录加入 `PATH`。

```bash
mkdir -p ~/.local/bin
ln -sf "/Applications/Aexus Reader.app/Contents/MacOS/aexus-reader" ~/.local/bin/aexus-reader
ln -sf "/Applications/Aexus Reader.app/Contents/MacOS/aexus-mind" ~/.local/bin/aexus-mind
```

让本地 Agent 先读取资料库统计和检索结果，再按到期卡片拟定复习计划。以下命令通过 `--json` 输出结构化数据，最后一条列出可用脑图骨架。

```bash
aexus-reader library stats --json
aexus-reader search "GPU AND Cache" --json
aexus-reader review due --json
aexus-mind skeletons --details --json
```

## 从源码构建

CI 使用 Node.js 22 和 Rust 1.95.0。macOS 需安装 Xcode Command Line Tools，Windows 需安装 Visual Studio C++ 桌面开发工具和 WebView2。

```bash
npm ci
npm run fetch-pdfium
npm run check:brand
npm run check:contracts:full
npm run build
cargo test --workspace --locked
```

用 `npx tauri dev` 启动开发环境。按目标平台选择打包命令。

```bash
npx tauri build --bundles dmg    # macOS
npx tauri build --bundles nsis   # Windows
```

## 开源许可与独立非关联声明

本项目采用 [**MIT License**](LICENSE) 开源许可。

> **独立开源与非关联声明**：Aexus Reader 是从零独立开发的开源软件项目，与任何商业笔记、阅读、脑图或闪卡软件及其权利人均无隶属、合作、授权或官方背书关系。文档与代码中提及的 `.xmind`、`.marginnotes`、`.marginpkg`、`.apkg` 等文件扩展名仅用于客观说明本地文件格式导入/导出互操作兼容性；相关商标与名称的所有权归其各自权利人所有。
