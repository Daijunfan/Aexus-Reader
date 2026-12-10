<div align="center">

<img src="assets/app-icon.png" width="96" height="96" alt="Aexus Reader" />

<h1>Aexus Reader</h1>

<p><strong>原生 macOS 深度精读 · 多骨架双向脑图 · 实时 Markdown/Mermaid 代码 · FSRS v5 科学复习</strong></p>

<p>
  <a href="README.md"><strong>简体中文</strong></a> ·
  <a href="README.en.md">English</a> ·
  <a href="cross/README.md">macOS / Windows 跨平台版</a> ·
  <a href="#一键下载与安装">一键下载 DMG</a> ·
  <a href="#使用说明">使用说明</a> ·
  <a href="#界面一览">界面一览</a> ·
  <a href="#核心特性">核心特性</a> ·
  <a href="#cli-与-ai-agent-自动化">CLI &amp; Agent</a> ·
  <a href="#从源码构建">源码构建</a>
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
    <img src="https://img.shields.io/badge/%E4%B8%80%E9%94%AE%E4%B8%8B%E8%BD%BD_macOS_DMG-Reader.app_(Apple_Silicon)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="一键下载 macOS DMG" />
  </a>
  <a href="https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-cross-Windows-x64-setup.exe">
    <img src="https://img.shields.io/badge/%E4%B8%80%E9%94%AE%E4%B8%8B%E8%BD%BD_Windows_EXE-Windows_x64_(v4_%E8%B7%A8%E5%B9%B3%E5%8F%B0%E7%89%88)-0078D4?style=for-the-badge&logo=windows11&logoColor=white" alt="一键下载 Windows EXE" />
  </a>
</p>

<sub>100% 本地优先 · 零订阅零云锁 · 纯原生 Swift / AppKit 极速架构 · 内置 <code>aexus-reader</code> 与 <code>aexus-mind</code> 双 CLI</sub>

<br /><br />

<img src="Docs/images/hero-study-split.png" alt="Aexus Reader — 左脑图右文档分屏深度精读工作台" width="100%" />

<sub><strong>左脑图 · 右文档分屏精读</strong> — 原文划选即摘录为可拖拽、可合并、可回源的知识卡片；多骨架无限画布、分组框、跨节点关系线与 FSRS v5 记忆曲线原生融为一体。</sub>

</div>

---

## 为什么是 Aexus Reader？

深度阅读、知识拆解、脑图重构、间隔复习与 AI 自动化，长期以来被迫割裂在三四个昂贵的闭源订阅软件之间——数据锁在云端、导出残缺、动辄几百 MB 的 Electron 内存占用、无法被脚本与 AI Agent 驱动。

**Aexus Reader** 用纯原生 **Swift 6 + AppKit + SwiftUI + SQLite WAL/FTS5** 从零打造了一座真正属于你自己的 macOS 知识工作台：

| 维度 | 传统闭源阅读 / 脑图 / 闪卡割裂方案 | **Aexus Reader** |
| :--- | :--- | :--- |
| **原生性能** | 跨平台套壳或重型渲染，大 PDF / 大脑图掉帧发热 | **500 页 PDF 120 fps 丝滑滚动** · 80 章 EPUB **1.03s 秒开** · 2,000 节点脑图热布局 **p95 2.04 ms** |
| **脑图体验** | 卡片只能简单连线，缺少现代脑图排版与美学 | **原生多骨架脑图引擎**：23 种结构骨架、彩虹分支、总结框、外框、关系线、演讲/禅模式、完整读写 `.xmind` |
| **代码双向同步** | 只能鼠标点点点，无法用键盘流或让 LLM 直接编辑脑图 | **Markdown / Mermaid 实时双向代码视图**：左侧写代码、右侧画布毫秒级同步，支持一键复制图/码与撤销重做 |
| **科学复习** | 简陋 SM-2 或需要手动折腾同步 Anki | **内置 FSRS v5 + SM-2 双调度引擎**、挖空卡片 `{{c1::...}}`、回忆遮罩、原文对照、一键导出 Anki `.apkg` |
| **数据主权** | 强绑定账号、按年订阅、私有闭源格式难以迁移 | **100% 本地优先、MIT 开源免费**：本地 SQLite + 笔记本级历史版本库 + APFS 友好 `.aexusbackup` 定时增量备份 |
| **AI Agent 友好** | 无开放 CLI，外部工作流难以读写笔记与脑图 | **CLI-First 双引擎**：`aexus-reader` + `aexus-mind` 全覆盖 JSON 输出与实时 Unix Socket IPC |

---

## 一键下载与安装

### 方式一：直接下载安装包（推荐）

- **macOS（原生 Swift 版）**：下载 [**`Aexus-Reader-macOS-arm64.dmg`**](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-macOS-arm64.dmg)（也可以访问 [Releases 页面](https://github.com/Daijunfan/Aexus-Reader/releases/latest) 校验 `SHA256SUMS.txt`）。
  - **系统要求**：**Apple Silicon（M1 / M2 / M3 / M4）** 且 **macOS 14.0（Sonoma）及以上**。若为 Intel 芯片 Mac 或低于 macOS 14.0，系统会提示“此类型 Mac 不支持此应用程序”。
  - 双击打开 DMG，将 **`Reader.app`** 拖入右侧 **`Applications`** 文件夹。
  - **首次启动说明**：作为完全免费的社区开源软件，本安装包采用开源自签（未经付费 Apple Developer 公证）。若首次打开提示“无法验证开发者”或“已损坏”，在终端运行一行标准 macOS 解除隔离命令即可立刻启动：

```bash
xattr -cr /Applications/Reader.app
```

- **Windows（跨平台版，`v4` 分支构建）**：下载 [**`Aexus-Reader-cross-Windows-x64-setup.exe`**](https://github.com/Daijunfan/Aexus-Reader/releases/latest/download/Aexus-Reader-cross-Windows-x64-setup.exe) 双击安装即可。

> [!TIP]
> **可选：启用全局双命令行工具（`aexus-reader` 与 `aexus-mind`）**
>
> ```bash
> mkdir -p ~/.local/bin
> ln -sf /Applications/Reader.app/Contents/Resources/bin/aexus-reader ~/.local/bin/aexus-reader
> ln -sf /Applications/Reader.app/Contents/Resources/bin/aexus-mind ~/.local/bin/aexus-mind
> ```

---

## 使用说明

Aexus Reader 的核心设计理念是**「导入 → 精读摘录 → 脑图 / 代码重构 → FSRS v5 复习 → 本地版本与备份」**一条龙闭环，5 分钟即可上手：

### 1. 导入文档与管理资料库
- **快速导入**：点击右上角 **`+ 导入`**（或按 `⌘O`），或直接将本地 **PDF、EPUB、Markdown、Word / PPT / Excel / Pages / Keynote、图片、音视频（MP4/MOV/MP3/M4A）** 拖入资料库窗口。
- **零风险托管**：文档会自动托管至本地资料库，多级文件夹与 `#标签` 自由归类；支持多选批量建学习集、移动、打标签、移入回收站或恢复，彻底删除也不会误删磁盘原文件。
- **五套主题与外观切换**：点击左上角 **`≡`** 切换 **白色 / 棕褐色 / 灰色 / 暗黑 / 绿色** 五套全局护眼主题，可独立控制「暗黑模式下图片颜色校正」（彩色插图不反色）及默认复习算法（**FSRS v5 / SM-2**）。

### 2. 单文档深度精读
- **阅读模式与排版**：点击右上角工具栏切换**竖向滚动 / 翻页 / 双页阅读**；EPUB 支持独立调节字体、字号、行距、页边距与两端对齐；按下沉浸按钮可切入**无干扰沉浸阅读 / 沉浸书写模式**。
- **划选摘录与批注**：直接拖选正文文本或使用**框选摘录 / Apple Vision 离线 OCR**，支持 16 色高亮、页边**扩展笔记（页内 / 页边 / 折叠）**、**书页折叠**、**虚拟书页重组**（跨多份 PDF 抽取重组页面流）及多图层手写笔迹。
- **侧栏导航**：右侧抽屉一键切换**目录、缩略图、书签、手写批注、摘录列表**，随时搜索当前文档摘录或按颜色筛选。

### 3. 学习集分屏与多骨架双向脑图
- **创建学习集**：选中 1 份或多份相关文档，点击 **`新建学习集`**（`⌘N`）进入**左脑图 · 右文档**四向分屏精读模式（支持点击分屏切换按钮自由调整左右/上下位置）。
- **快速构建脑图树**：
  - 点击脑图工具栏 **`同级`**（或按 **`Return`**）：在当前选中节点下方新增**同级主题**；
  - 点击脑图工具栏 **`子主题`**（或按 **`Tab`**）：在当前选中节点右侧新增**下级子主题**；
  - 也可直接从右侧原文划选摘录自动生成卡片，拖拽节点即可自由重组层级或合并多张卡片（`⌘M`）；点击卡片上的回源图标（`⌘L`）瞬间跳回原书对应页码与高亮位置。
- **样式与骨架定制**：点击脑图工具栏右侧**格式检查器（`⌥⌘I`）**，自由切换 23 种结构骨架（思维导图、逻辑图、组织架构图、树状图、鱼骨图、时间轴等）、彩虹分支、外框、概要、跨节点关系线与配色主题。

### 4. 实时双向代码视图（Markdown / Mermaid）
- 点击脑图工具栏左上角 **`导图 ⌄`** → 选择 **`代码`**，左侧展开原生语法高亮编辑器（支持 **Markdown 大纲** 与 **Mermaid `mindmap`** 两种格式一键切换），右侧实时同步渲染脑图画布。
- 左侧敲代码、右侧画布毫秒级更新；在右侧画布拖拽或修改节点，左侧代码同样实时回写，完整支持 `⌘Z / ⇧⌘Z` 撤销重做、内置示例模板、一键**复制代码 / 复制高清 PNG / 导出 `.xmind`、`.mmd`、`.md`**。

### 5. FSRS v5 科学记忆复习与导出迁移
- **生成复习卡组**：在学习集中按 `⇧⌘R` 或点击顶栏 **`复习`**，自动把脑图卡片与挖空重点（`{{c1::关键词}}`）同步到 FSRS v5 复习队列。
- **渐进式挖空与四档评分**：复习时按 **`Space`** 逐个揭示挖空或翻面，按 **`1` 重来 / `2` 困难 / `3` 良好 / `4` 简单** 记录回忆质量；右侧可一键呼出**脑图 / 原文 / 双栏对照**回溯上下文，右下角支持**草稿纸手写演算**，顶栏可查看年度**复习热力图与记忆分布统计**。
- **开放导出与迁移**：点击导出面板一键导出 **Anki `.apkg`**（含 MathJax 公式与填空）、**开放学习包 `.opkg`**、**Markdown**、**OPML**、**高清 PNG / SVG** 或 **PDF**；也支持直接导入 `.marginnotes` / `.marginpkg` / `.opkg` / `.xmind` / `.opml`。

### 6. 本地版本库、定时备份与常用快捷键
- **版本库与整库备份**：左侧栏进入 **`版本库`** 可随时手动/自动留档、预览增删改差异并安全回滚；进入 **`备份与恢复`** 支持 `完整文库 / 学习集原文 / 笔记与历史版本 / 仅笔记` 四种 `.aexusbackup` 模式及定时计划自动备份。
- **高频快捷键速查**（应用内随时按 **`⌘/`** 呼出完整快捷键浮层）：

| 快捷键 | 功能说明 | 快捷键 | 功能说明 |
| :--- | :--- | :--- | :--- |
| **`⌘1` / `⌘2` / `⌘3`** | 切换文档库 / 学习集库 / 复习卡组 | **`Return` / `Tab`** | 脑图新增 **同级主题** / **子主题** |
| **`⌘K` / `⇧⌘F`** | 全局全文闪搜（文档 / 摘录 / 卡片 / 批注） | **`⌘E` / `⇧⌘O`** | 一键摘录到脑图 / 离线 OCR 框选识别 |
| **`^1` ~ `^6`** | 切换脑图分屏 / 纯阅读 / 纯脑图 / 大纲 / 复习 | **`⌘M` / `⌘L`** | 合并选中卡片 / 卡片回源定位至原文 |
| **`⌥⌘I`** | 打开 / 收起脑图样式与卡片检查器 | **`Space` / `1`–`4`** | 复习揭示答案 / 四档 FSRS 评分 |
| **`⌘O` / `⌘N`** | 导入本地文档 / 新建学习集 | **`⌘/`** | 打开完整快捷键指南面板 |

---

## 界面一览

### 1. 双向实时代码 · Markdown / Mermaid 与双向脑图毫秒同步

专为开发者、研究员与键盘流打造的**实时代码工作台**：在左侧原生语法高亮编辑器（带精准对齐行号栏、`⌘Z / ⇧⌘Z` 原子撤销重做）中编写标准 **Markdown 大纲**或 **Mermaid 语法**，右侧脑图画布实时渲染彩虹分支与结构骨架；反向在画布中拖拽节点、调整结构，左侧代码同步更新。

<div align="center">
  <img src="Docs/images/livecode-bidirectional-dark.png" alt="Aexus Reader — Markdown / Mermaid 双向实时代码与暗黑脑图画布" width="100%" />
  <sub><em>Live Code 双向工作台（夜间暗黑主题）：支持 Markdown / Mermaid 瞬时切换、内置示例模板、已同步状态指示与一键复制代码/高清脑图</em></sub>
</div>

---

### 2. 多骨架无限画布 · 23 种骨架、样式检查器与四向分屏

点击右侧检查器即可自由定制**节点形状、填充、边框、线型、彩虹分支、配色主题与 23 种结构骨架**（思维导图、逻辑图、组织架构图、树状图、括号图、鱼骨图、时间轴、矩阵等），并支持**左图右文 / 左文右图 / 上图下文 / 上文下图**四向分屏自由切换。

<div align="center">
  <img src="Docs/images/mindmap-inspector.png" alt="Aexus Reader — 脑图样式检查器与双栏精读分屏" width="100%" />
  <sub><em>悬浮样式检查器：快捷样式、12 种节点几何形态、全局字号与配色主题实时生效，不遮挡原文精读视区</em></sub>
</div>

---

### 3. 夜间暗黑精读 · 零白边炫光与智能文档反色

深色模式下，不仅全局工具栏、脑图画布与编辑器无缝切换暗色，**PDF 文档纸面也经过精心调校的柔和暗黑适配**——保留清晰高亮色彩对比度，深夜精读论文零刺眼白底炫光。

<div align="center">
  <img src="Docs/images/study-split-dark.png" alt="Aexus Reader — 暗黑模式深度精读分屏" width="100%" />
  <sub><em>暗黑模式双栏联动：深色脑图、暗黑论文纸面与高对比度双色摘录高亮和谐统一</em></sub>
</div>

---

### 4. 五套护眼阅读主题 · 为长时间精读而生

内置 **纯白（Light）· 暖纸（Parchment）· 护眼绿（Eye-Care）· 柔灰（Soft Gray）· 暗黑（Dark）** 五套全局协调的主题方案，覆盖工具栏、目录侧栏、PDF 纸面与 EPUB 独立排版引擎，一键切换。

<div align="center">
  <img src="Docs/images/themes-5-modes.png" alt="Aexus Reader — 五套护眼阅读主题横评" width="100%" />
  <sub><em>五套护眼主题实机对比：每一套主题都独立调校文字对比度、纸面色温与高亮通透度</em></sub>
</div>

---

### 5. FSRS v5 科学记忆复习工作室 · 挖空卡片与原文对照

把阅读摘录与挖空题（`{{c1::主动回忆}}`）直接送入复习卡组：内置新一代 **FSRS v5** 与 **SM-2** 调度算法，提供 **重来 / 困难 / 良好 / 简单** 四档动态间隔预览、右侧一键**原文页码对照**、年度热力图统计与本地语音朗读，并支持无损导出 Anki `.apkg`。

<div align="center">
  <img src="Docs/images/review-fsrs.png" alt="Aexus Reader — FSRS v5 记忆复习工作室与原文对照" width="100%" />
  <sub><em>FSRS v5 复习工作台：卡片 / 脑图 / 文档 / 双栏四种复习视角、四档科学间隔按钮与右侧一键回溯原书页码</em></sub>
</div>

---

### 6. 本地资料库 · 多格式托管、版本历史与整库备份

统一的资料库视角管理你的全部 **PDF、EPUB、Markdown、Office / iWork、音视频与学习集**：支持嵌套文件夹与多级标签分类、自动托管副本（彻底删除绝不误删磁盘原文件）、**笔记本级本地历史版本**与 **`.aexusbackup` 整库增量定时备份**。

<div align="center">
  <img src="Docs/images/library-home.png" alt="Aexus Reader — 本地资料库、文件夹、版本库与备份中心" width="100%" />
  <sub><em>资料库主页：PDF / EPUB / Markdown 原生封面预览、学习集快捷入口、本地版本库与整库备份与恢复</em></sub>
</div>

---

## 核心特性

### 深度阅读与纸面批注
- **全格式本地支持**：PDF、EPUB（独立字体/字号/行距/页边距/两端对齐排版）、Markdown、TXT/RTF、HTML/WebArchive、Word/PPT/Excel/Pages/Keynote、图片，以及 **MOV / MP4 / M4V / MP3 / M4A** 本地音视频毫秒级片段摘录与截图回源。
- **扩展笔记（Extended Notes）**：在 PDF 任意段落支持**页内插入 / 页边留白 / 折叠**三种显示方式，自由混合文字、LaTeX 公式、图片与手写笔迹，导出压平 PDF / PNG 长图或可编辑批注。
- **书页折叠（Page Folding）**：按章节目录或跨页选区折叠隐藏次要内容，支持展开预览中跨页拖拽边界与单区域/可见区域高清导出。
- **虚拟书页重组（Virtual Page Reorganization）**：跨多份 PDF 自由抽取、排序、重复组合虚拟阅读流，四类继承策略保留双向摘录同步与原页回源。
- **附属笔记本 & 手写图层**：原文旁一键挂载空白/点阵/方格/横线附属笔记本同步翻页；多手写图层独立开关、参考叠加、回忆模式遮罩与原子撤销。
- **原生 Vision OCR & 智能裁边**：Apple Vision 框架本地离线框选文字识别，零联网消耗；自动智能裁切白边与 16 色摘录高亮。

### 多骨架脑图与知识重构
- **原生 AppKit 渲染画布**：空间索引加速、5,000 节点级大导图流畅缩放平移，支持 23 种经典骨架、彩虹分支、边界框、总结框、自由主题、跨节点关系连线与标签/标记系统。
- **四种创作视图无缝切换**：**导图（Map）· 大纲（Outline）· 任务看板（Tasks）· 实时双向代码（Markdown / Mermaid）**。
- **完整 `.xmind` 生态兼容**：既可在学习集分屏中使用，也可通过「文件 → 脑图文件…」独立打开编辑任意 `.xmind` 工作簿，支持导出 PNG / SVG / PDF / Markdown / Mermaid / OPML / `.xmind`。
- **演讲模式与禅模式（Pitch / Zen）**：一键从知识脑图进入全屏演示与专注整理。

### 数据主权、安全备份与迁移
- **SQLite WAL + FTS5 全文检索引擎**：支持 `AND / OR / NOT / NEAR / file:` 结构化布尔全文搜索与 `⌘K` 全局闪搜。
- **笔记本级本地版本库**：支持手动留档与返回首页/空闲自动留档，对象级内容去重，支持差异预览与安全回滚。
- **`.aexusbackup` 整库备份与计划任务**：支持 `full` / `study-documents` / `notes-only` / `notes-and-history` 四种模式、APFS 友好增量写入、定时计划（每小时/6h/12h/每日/每周）、独立库恢复、合并与替换。
- **平滑迁移兼容**：支持导入标准 `.marginnotes` / `.marginpkg` / `.opkg` / `.xmind` / `.opml` 文件，无痛承接已有知识资产。

---

## 系统架构

所有核心业务与存储能力全部沉淀在纯原生 Swift 模块层中，GUI、双 CLI 与后台无头宿主机共享同一套数据库、偏好契约与引擎实现：

```mermaid
flowchart LR
  subgraph Entry["入口层 (Multicall & CLI)"]
    GUI["Reader.app (SwiftUI + AppKit)"]
    CLI1["aexus-reader CLI"]
    CLI2["aexus-mind CLI"]
  end

  subgraph Core["核心引擎层 (Pure Swift 6)"]
    MC["AexusCore (SQLite WAL · FTS5 · IPC · Backup · Versions)"]
    RE["ReaderEngine (PDFKit · EPUB · Media · Extended Notes · Folds · Ink · OCR)"]
    MM["MindMapEngine & MindMapCanvas (23 Skeletons · Live Code MD/MMD · .xmind)"]
    RV["ReviewEngine (FSRS v5 · SM-2 · Cloze · Anki .apkg · PDF/MD Export)"]
  end

  GUI --> MC
  CLI1 --> MC
  CLI2 --> MM
  MC --> RE
  MC --> MM
  MC --> RV
```

---

## CLI 与 AI Agent 自动化

Aexus Reader 原生内置两套强类型命令行接口，支持 `--json` / `--jsonl` 机器可读输出、版本冲突乐观锁（`--if-revision`）与隔离无头运行，非常适合接入 **Claude Code / Codex / OpenClaw / Aexus Bot** 等 AI Agent 工作流：

```bash
# 查看资料库统计与全文布尔检索
aexus-reader library stats --json
aexus-reader search 'FSRS AND (记忆 OR 遗忘)' --json

# 导入文档、创建学习集、向脑图追加卡片并生成复习卡组
aexus-reader doc import ~/Papers/attention.pdf --json
aexus-reader study create --title "Transformer 精读" --docs <doc-id> --json
aexus-reader mindmap add --studyset <study-id> --title "Scaled Dot-Product Attention" --color 2 --json

# 实时控制运行中的 Reader.app 或直接操作学习集原生脑图工作簿
aexus-reader app status --json
aexus-mind study <study-id> status
aexus-mind render outline.md --output map.png --theme classic --scale 2

# 一键本地版本留档与整库备份
aexus-reader versions save --studyset <study-id> --note "精读完结"
aexus-reader backup export --mode full --out ~/Backups/library.aexusbackup
```

完整命令契约见 [Docs/CLI_Coverage.md](Docs/CLI_Coverage.md)。

---

## 从源码构建

### 环境要求
- **macOS 14.0+**（推荐 Apple Silicon M1–M4）
- **Xcode 26+ / Swift 6.2+**（目标运行系统兼容 **macOS 14.0+**）
- **Python 3**（用于应用签名打包与 DMG 制作）

### 编译、测试与打包

```bash
# 1. 克隆仓库
git clone https://github.com/Daijunfan/Aexus-Reader.git
cd Aexus-Reader

# 2. 构建全部目标（Reader GUI + aexus-reader + aexus-mind）
swift build

# 3. 运行全量 1,059 项无头自动化测试（零弹窗、不触碰个人资料库）
AEXUS_HEADLESS_TEST=1 swift test

# 4. 编译 Release 版并一键安装 /Applications/Reader.app 与双 CLI 软链接
./Scripts/package_app.sh

# 5. 构建可分发的 macOS DMG 安装包（输出至 dist/Aexus-Reader-macOS-arm64.dmg）
./Scripts/build_dmg.sh
```

---

## 实测性能基准

在 Apple Silicon（macOS）上的真实基准实测（可通过 `Scripts/benchmark_pdf_scroll.py` 与 `swift test` 复现）：

| 基准场景 | 实测表现 |
| :--- | :--- |
| **500 页大体积 PDF 连续滚动** | **120.0 fps**（240/240 帧满帧，零掉帧） |
| **80 章长篇 EPUB 首次解析打开** | **1.03 s**（较前代提速 **3.7×**，峰值常驻内存降低 **175 MiB**） |
| **2,000 节点大脑图热布局** | **p95 2.04 ms**（较前代提速 **2.76×**） |
| **5,001 节点超大导图热布局** | **p95 16.9 ms**（冷布局 **38.3 ms**） |
| **5,000 条摘录全库 `.aexusbackup` 导出** | **114.3 ms**（峰值内存 **45.9 MiB**） |
| **全量自动化测试套件** | **1,059 tests · 0 failures** |

---

## 文档导航 & Aexus 生态

| 文档 | 说明 |
| :--- | :--- |
| [Docs/Architecture.md](Docs/Architecture.md) | 模块边界、异步仓储、Provider 注册机制与离屏快照架构 |
| [Docs/CLI_Coverage.md](Docs/CLI_Coverage.md) | `aexus-reader` / `aexus-mind` 完整命令矩阵与 53 项共享偏好 |
| [Docs/MINDMAP_INTEGRATION.md](Docs/MINDMAP_INTEGRATION.md) | 原生脑图工作簿引擎、书页重组、扩展笔记与本地备份细节 |
| [CHANGELOG.md](CHANGELOG.md) | 版本更新日志 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 开发环境与贡献指南 |
| [SECURITY.md](SECURITY.md) | 本地优先隐私承诺与安全漏洞披露 |

**Aexus 开源家族**：[Aexus Bot](https://github.com/Daijunfan/Aexus-Bot)（多智能体与 AI 情报工作台） · [Aexus Code](https://github.com/Daijunfan/Aexus-Code) · [Aexus Note](https://github.com/Daijunfan/Aexus-Note) · **Aexus Reader**

---

## 开源许可与商标声明

本项目采用 [**MIT License**](LICENSE) 开源许可，欢迎 Star、Fork、提交 Issue 与 Pull Request！
内嵌脑图模块附加许可见 [Sources/MindMapCore/LICENSE-MindMap.txt](Sources/MindMapCore/LICENSE-MindMap.txt)。

> **独立开源与非关联声明**：Aexus Reader 是从零独立开发的开源软件项目，与 AexusNote、Xmind、Anki 或任何其他商业软件及其权利人均无隶属、合作、授权或官方背书关系。文档中提及的 `.xmind`、`.marginnotes`、`.marginpkg`、`.apkg` 等扩展名仅用于客观说明本地文件格式导入/导出互操作兼容性；相关商标及名称的所有权归其各自权利人所有。
