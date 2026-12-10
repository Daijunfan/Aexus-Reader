<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus-Reader-cross" />

<h1>Aexus-Reader-cross</h1>

<p><strong>macOS &amp; Windows 跨平台深度精读 · 23 骨架 Canvas 2D 脑图 · Markdown/Mermaid 实时双向代码 · FSRS v5 科学复习</strong></p>

<p>
  <a href="README.md"><strong>简体中文</strong></a> ·
  <a href="README.en.md">English</a> ·
  <a href="#安装与快速开始">下载与安装</a> ·
  <a href="#核心特性">核心特性</a> ·
  <a href="#系统架构">系统架构</a> ·
  <a href="#cli-与-ai-agent-自动化">CLI &amp; Agent</a> ·
  <a href="#从源码构建">源码构建</a>
</p>

<p>
  <img src="https://img.shields.io/badge/version-v4.0.0-5b5ce6?style=flat-square" alt="v4.0.0" />
  <img src="https://img.shields.io/badge/macOS-14.0%2B_Apple_Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS" />
  <img src="https://img.shields.io/badge/Windows-10%2F11_x64-0078D6?style=flat-square&logo=windows&logoColor=white" alt="Windows" />
  <img src="https://img.shields.io/badge/Rust-Tauri_v2_%2B_PDFium_%2B_Canvas_2D-f05138?style=flat-square&logo=rust&logoColor=white" alt="Rust + Tauri v2" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-0d9488?style=flat-square" alt="MIT License" /></a>
</p>

<sub>本地文库 · macOS 与 Windows · SQLite、PDFium 与离线备份 · 内置 <code>aexus-reader</code> 和 <code>aexus-mind</code></sub>

</div>

---

## 为什么选择 Aexus-Reader-cross？

**Aexus-Reader-cross** 以 **Rust 核心 + Tauri v2 + TypeScript / React + 纯 Canvas 2D + PDFium** 打造真正跨 **macOS** 与 **Windows** 的本地优先知识工作台：重计算（PDFium 离屏瓦片渲染、23 骨架脑图确定性布局与编解码、SQLite WAL/FTS5 全文检索、FSRS v5 & SM-2 调度、SHA-256 版本库与整库备份）全部沉淀在原生 Rust 引擎层，前端使用纯 Canvas 2D 高帧率渲染，确保大体积文档与数千节点脑图同样丝滑流畅、内存克制、安装包轻量。

- **阅读与脑图**。五套主题覆盖纯白、暖纸、护眼绿、柔灰和暗黑。学习集支持分屏精读、16 色高亮、格式检查器、Markdown/Mermaid 编辑与 FSRS 复习。
- **本地文件格式**。文库使用 SQLite。备份使用 <code>.aexusbackup</code>，学习集可导出 <code>.opkg</code>，脑图可读写 <code>.xmind</code>，复习卡可导出到 Anki。
- **零风险本地托管**：导入文档自动复制托管至 `ManagedDocuments/`，彻底删除仅清理托管副本，绝不误删磁盘原始文件。

---

## 安装与快速开始

### macOS (Apple Silicon / Intel)

v3.12.1 的 Apple Silicon 原生版本可从 [v3.12.1](https://github.com/Daijunfan/Aexus-Reader/releases/tag/v3.12.1) 下载 `Aexus-Reader-3.12.1-macOS-arm64.dmg`。要运行本分支的 macOS 跨端版本，请在本机安装下文所列依赖，执行 `npx tauri build --bundles app`。打包流程会获取目标架构的 PDFium，并把 `aexus-reader` 与 `aexus-mind` 放入应用的 `Contents/MacOS/`。

### Windows (Windows 10 / 11 x64)

1. 从 [v3.12.1](https://github.com/Daijunfan/Aexus-Reader/releases/tag/v3.12.1) 下载 `Aexus-Reader-cross-Windows-x64-setup.exe` 与 `SHA256SUMS-Windows-x64.txt`。
2. 在 PowerShell 执行 `Get-FileHash .\Aexus-Reader-cross-Windows-x64-setup.exe -Algorithm SHA256`，与 Windows 校验文件中的值比对。
3. 运行 NSIS 安装程序。程序通过 Microsoft Edge WebView2 显示界面。安装目录同时包含 `aexus-reader.exe` 与 `aexus-mind.exe`，可在该目录运行，也可将该目录加入 PATH。

---

## 核心特性

### 1. 深度精读与纸面批注
- **全格式本地支持**：PDF（PDFium 高清离屏瓦片 + 文本选区层）、EPUB（独立字体/字号/行距排版引擎）、Markdown / TXT / HTML / Office（DOCX/PPTX/XLSX）、图片与本地音视频（MP4/MOV/MP3/M4A 毫秒级片段摘录）。
- **五套全局护眼主题**：白色（Light）、暖纸（Parchment）、护眼绿（Eye-Care）、柔灰（Soft Gray）与暗黑（Dark），暗黑模式下柔和反转纸面与文字并智能保留彩色插图原色。
- **16 色摘录与纸面增强**：16 色高亮摘录（自动按主题切换 `multiply` / `screen` 混合保证高对比度）、页边扩展笔记（支持 Markdown 与 KaTeX 公式）、书页折叠、跨文档虚拟书页重组、空白/点阵/方格/横线向量 PDF 笔记本生成、手写批注图层、以及系统原生离线 OCR（macOS Apple Vision / Windows WinRT OCR）。

### 2. 四向分屏学习集与 23 骨架 Canvas 2D 脑图
- **四向磁吸分屏**：支持左图右文 / 左文右图 / 上图下文 / 上文下图自由切换，分割线拖拽支持黄金比例磁吸（38.2% / 50% / 61.8%）与双击重置。
- **23 种结构骨架 + 混排子骨架**：思维导图（平衡/顺时针/逆时针/左/右）、逻辑图（右/左）、括号图（右/左）、组织架构图（下/上）、树状图（右/左）、时间轴（水平/上/下/垂直）、鱼骨图（左/右）、矩阵图（行/列）、树型表格（水平/垂直），任意子主题均可独立指定不同子骨架实现混排。
- **悬浮样式检查器**：`样式 | 导图 | 结构` 三分页悬浮面板，提供快捷样式（紧急/重要/删除线/默认）、12 种节点几何形态、填充/边框/文字排版、彩虹分支、分组外框、概要括号与跨节点关系连线。
- **实时双向 Live Code**：一键切入 Markdown / Mermaid 语法编辑器，精准行号、内置示例模板、左侧写代码毫秒级同步画布，右侧画布修改实时回写代码，支持一键复制高清 PNG 与导出 `.xmind` / `.svg` / `.md` / `.opml`。

### 3. FSRS v5 & SM-2 科学记忆复习
- 内置 19 权重 **FSRS v5** 幂律遗忘曲线与经典 **SM-2** 双引擎调度器。
- 支持渐进式挖空（`{{c1::关键词::提示}}`）与 KaTeX 数学公式、四档实时动态间隔预测按钮（`1 重来 / 2 困难 / 3 良好 / 4 简单`）、右侧**原文对照**精读预览、草稿纸手写演算、365 天年度复习热力图统计与一键导出标准 Anki `.apkg`。

### 4. 数据主权、本地版本库与 `.aexusbackup` 整库备份
- **SQLite WAL + FTS5 全文检索**：支持 `AND / OR / NOT / NEAR / file:` 结构化布尔查询与 `⌘K / Ctrl+K` 全局闪搜。
- **笔记本级本地版本库**：SHA-256 内容寻址对象去重、随时手动留档、恢复前差异预览与自动保护快照、空间整理（VACUUM）。
- **`.aexusbackup` 整库增量备份**：支持 `full / studyDocuments / notesAndHistory / notesOnly` 四种模式、全量 SHA-256 完整性校验、定时计划配置与独立资料库一键恢复。

---

## 系统架构

```mermaid
flowchart LR
  subgraph UI["桌面前端与 CLI 入口"]
    GUI["Aexus Reader Desktop (Tauri v2 + React + Canvas 2D)"]
    CLI1["aexus-reader CLI"]
    CLI2["aexus-mind CLI"]
  end

  subgraph Rust["纯 Rust 跨平台核心引擎"]
    Core["aexus-core (SQLite WAL/FTS5 · PDFium · EPUB · Native OCR · Versions · .aexusbackup)"]
    Mind["aexus-mind (23 Skeletons · Mixed Layout · Live Code MD/MMD · .xmind · SVG)"]
    Review["aexus-review (FSRS v5 · SM-2 · Cloze · Heatmap · Anki .apkg)"]
  end

  GUI --> Core
  CLI1 --> Core
  CLI2 --> Mind
  Core --> Mind
  Core --> Review
```

---

## CLI 与 AI Agent 自动化

两个原生 Rust CLI 共享同一套核心引擎与数据库契约，均支持 `--json` 机器可读输出，开箱适配 macOS Terminal 与 Windows PowerShell：

```bash
# 查看资料库统计、内置示例初始化与 FTS5 布尔检索
aexus-reader library stats --json
aexus-reader search 'FSRS AND (记忆 OR 遗忘)' --json

# 导入文档、创建空白笔记本、创建学习集并追加脑图节点
aexus-reader doc import ./paper.pdf --json
aexus-reader doc notebook --title "公式推导本" --paper grid --pages 20 --json
aexus-reader study create --title "深度精读" --docs <doc-id> --json
aexus-reader mindmap add --studyset <study-id> --title "核心定理" --color 2 --json

# FSRS v5 复习调度、导出 Anki / OPKG / SVG 与整库备份
aexus-reader review sync --studyset <study-id> --json
aexus-reader review due --json
aexus-reader export opkg --studyset <study-id> --out study.opkg
aexus-reader backup export --mode full --out ./library.aexusbackup
aexus-reader backup inspect ./library.aexusbackup --json

# aexus-mind 独立与学习集脑图 CLI
aexus-mind skeletons
aexus-mind study <study-id> status --json
aexus-mind render outline.md --output map.svg --skeleton tree --dark
```

---

## 从源码构建

### 环境要求
- **Rust 1.85+**（`rustc` / `cargo`）
- **Node.js 20+**（`npm`）
- **macOS**：Xcode Command Line Tools（目标 macOS 14.0+）
- **Windows**：Visual Studio 2022 Build Tools（C++ Desktop Workload）与系统 Edge WebView2

### 本地编译、测试与打包

```bash
# 1. 安装前端依赖
npm install

# 2. 自动下载当前平台的 PDFium 动态库（macOS libpdfium.dylib / Windows pdfium.dll）
npm run fetch-pdfium

# 3. 运行全量 Rust 单元测试 + 端到端集成测试 + 品牌合规检查
cargo test --workspace
npm run check:brand

# 4. 启动本地开发模式
npx tauri dev

# 5. 构建正式跨平台安装包（macOS 生成 .app，Windows 生成 NSIS .exe）与双 CLI
npx tauri build
cargo build --release --bin aexus-reader --bin aexus-mind
```

---

## 开源许可与独立非关联声明

本项目采用 [**MIT License**](LICENSE) 开源许可。

> **独立开源与非关联声明**：Aexus Reader 是从零独立开发的开源软件项目，与任何商业笔记、阅读、脑图或闪卡软件及其权利人均无隶属、合作、授权或官方背书关系。文档与代码中提及的 `.xmind`、`.marginnotes`、`.marginpkg`、`.apkg` 等文件扩展名仅用于客观说明本地文件格式导入/导出互操作兼容性；相关商标与名称的所有权归其各自权利人所有。
